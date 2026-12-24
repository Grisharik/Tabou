import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../l10n/l10n.dart';
import 'sandbox.dart';

/// Speaks the companion app's protocol, described in
/// sandbox/src/main/kotlin/dev/tabou/sandbox/Connection.kt.
class SandboxClient {
  SandboxClient(Stream<List<int>> input, this._send, {required this.onStatus}) {
    input.listen(_receive, onDone: _closed, onError: (_) => _closed());
  }

  final void Function(Uint8List data) _send;
  final void Function(SandboxStatus status) onStatus;
  final _processes = <int, _Process>{};
  var _nextId = 1;
  var _lost = false;

  /// Received bytes that do not make a whole frame yet.
  var _rest = Uint8List(0);

  static const _maxFrame = 32 << 20;

  void refresh() => _frame(_Out.refresh, 0);
  void install() => _frame(_Out.install, 0);
  void remove() => _frame(_Out.remove, 0);

  /// Completes when the command was sent; whether it could be started shows in
  /// its streams.
  SandboxProcess start(String command,
      {required String cwd, required Map<String, String> env}) {
    if (_lost) {
      throw SandboxException(tr('The connection to the environment was lost.'));
    }
    final id = _nextId++;
    final process = _processes[id] = _Process(
      write: (data) => _frame(_Out.stdin, id, data),
      closeStdin: () => _frame(_Out.closeStdin, id),
      kill: () => _frame(_Out.kill, id),
    );
    final body = BytesBuilder();
    void string(String s) {
      final bytes = utf8.encode(s);
      body
        ..add(_int32(bytes.length))
        ..add(bytes);
    }

    string(command);
    string(cwd);
    body.add(_int32(env.length));
    env.forEach((key, value) {
      string(key);
      string(value);
    });
    _frame(_Out.start, id, body.takeBytes());
    return process;
  }

  static Uint8List _int32(int v) =>
      (ByteData(4)..setInt32(0, v)).buffer.asUint8List();

  void _frame(int type, int id, [List<int> data = const []]) {
    if (_lost) return;
    // Large input goes in pieces, so that a kill does not wait behind it.
    const piece = 1 << 20;
    if (type == _Out.stdin && data.length > piece) {
      for (var at = 0; at < data.length; at += piece) {
        _frame(type, id,
            data.sublist(at, at + piece < data.length ? at + piece : data.length));
      }
      return;
    }
    final frame = Uint8List(9 + data.length);
    ByteData.sublistView(frame)
      ..setInt32(0, 5 + data.length)
      ..setUint8(4, type)
      ..setInt32(5, id);
    frame.setAll(9, data);
    _send(frame);
  }

  void _receive(List<int> chunk) {
    final Uint8List data;
    if (_rest.isEmpty) {
      data = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
    } else {
      data = Uint8List(_rest.length + chunk.length)
        ..setAll(0, _rest)
        ..setAll(_rest.length, chunk);
    }
    final view = ByteData.sublistView(data);
    var at = 0;
    while (data.length - at >= 9) {
      final length = view.getInt32(at);
      if (length < 5 || length > _maxFrame) return _closed();
      if (data.length - at < 4 + length) break;
      _handle(view.getUint8(at + 4), view.getInt32(at + 5),
          Uint8List.sublistView(data, at + 9, at + 4 + length));
      at += 4 + length;
    }
    _rest = Uint8List.fromList(Uint8List.sublistView(data, at));
  }

  void _handle(int type, int id, Uint8List data) {
    switch (type) {
      case _In.status:
        onStatus(_status(ByteData.sublistView(data), data));
      case _In.stdout:
        _processes[id]?.out.add(data);
      case _In.stderr:
        _processes[id]?.err.add(data);
      case _In.exit:
        _processes.remove(id)?.end(ByteData.sublistView(data).getInt32(0));
      case _In.failed:
        _processes.remove(id)
          ?..err.add(data)
          ..end(127);
    }
  }

  static SandboxStatus _status(ByteData view, Uint8List data) {
    var at = 0;
    String string() {
      final length = view.getInt32(at);
      at += 4 + length;
      return utf8.decode(Uint8List.sublistView(data, at - length, at));
    }

    final phase = string(), message = string();
    final progress = view.getFloat64(at), size = view.getInt64(at + 8);
    return SandboxStatus(
      SandboxPhase.values.asNameMap()[phase] ?? SandboxPhase.failed,
      message: trNative(message),
      progress: progress < 0 ? null : progress,
      sizeBytes: size < 0 ? null : size,
    );
  }

  void _closed() {
    if (_lost) return;
    _lost = true;
    for (final p in _processes.values.toList()) {
      p.end(-1);
    }
    _processes.clear();
  }
}

abstract final class _Out {
  static const start = 1, stdin = 2, closeStdin = 3, kill = 4;
  static const refresh = 5, install = 6, remove = 7;
}

abstract final class _In {
  static const status = 10, stdout = 11, stderr = 12, exit = 13, failed = 14;
}

class _Process implements SandboxProcess {
  _Process(
      {required void Function(List<int> data) write,
      required void Function() closeStdin,
      required void Function() kill})
      : _write = write,
        _closeStdin = closeStdin,
        _kill = kill;
  final void Function(List<int> data) _write;
  final void Function() _closeStdin, _kill;
  final out = StreamController<List<int>>();
  final err = StreamController<List<int>>();
  final _exit = Completer<int>();

  void end(int code) {
    if (_exit.isCompleted) return;
    out.close();
    err.close();
    _exit.complete(code);
  }

  @override
  Stream<List<int>> get stdout => out.stream;
  @override
  Stream<List<int>> get stderr => err.stream;
  @override
  Future<int> get exitCode => _exit.future;
  @override
  void write(List<int> data) => _write(data);
  @override
  void closeStdin() => _closeStdin();
  // Also after the end: programs left in the background are killed then.
  @override
  void kill() => _kill();
}
