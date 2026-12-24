import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../sandbox/sandbox.dart';

/// [value] as one bash word, whatever it contains.
String quote(String value) => "'${value.replaceAll("'", "'\\''")}'";

enum ProcessStop { timeout, cancelled }

/// Runs [command] and hands over its output as it arrives. Kills it on timeout
/// or cancel. Returns soon after the process exits even when something it left
/// behind still holds the pipes.
Future<({int exitCode, ProcessStop? stop})> runProcess(
  Sandbox sandbox,
  String command, {
  required void Function(List<int>) onStdout,
  required void Function(List<int>) onStderr,
  required Duration timeout,
  String cwd = '/root',
  Map<String, String> env = const {},
  List<int>? stdin,
  Future<void>? cancelled,
}) async {
  ProcessStop? stop;
  var running = true;
  SandboxProcess? process;
  final stopped = Completer<void>();
  void halt(ProcessStop why) {
    if (!running || stop != null) return;
    stop = why;
    process?.kill();
    stopped.complete();
  }

  final timer = Timer(timeout, () => halt(ProcessStop.timeout));
  unawaited(cancelled?.then((_) => halt(ProcessStop.cancelled)));
  try {
    final p = process = await sandbox.start(command, cwd: cwd, env: env);
    var last = DateTime.now();
    var open = 2;
    final drained = Completer<void>();
    StreamSubscription<List<int>> listen(
            Stream<List<int>> stream, void Function(List<int>) on) =>
        stream.listen((data) {
          last = DateTime.now();
          on(data);
        }, onError: (Object _) {}, onDone: () {
          if (--open == 0) drained.complete();
        });
    final out = listen(p.stdout, onStdout);
    final err = listen(p.stderr, onStderr);
    if (stop != null) p.kill();
    if (stdin != null) p.write(stdin);
    p.closeStdin();

    var code = -1;
    final exited = p.exitCode.then((c) => code = c);
    await Future.any([exited, stopped.future]);
    // A killed process should be gone at once; do not wait for ever.
    await exited.timeout(const Duration(seconds: 5), onTimeout: () => -1);
    // Give the pipes a moment: until both close, or nothing arrives.
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (!drained.isCompleted && DateTime.now().isBefore(deadline)) {
      await Future.any([
        drained.future,
        Future<void>.delayed(const Duration(milliseconds: 50)),
      ]);
      if (DateTime.now().difference(last) >
          const Duration(milliseconds: 250)) {
        break;
      }
    }
    unawaited(out.cancel());
    unawaited(err.cancel());
    return (exitCode: code, stop: stop);
  } finally {
    running = false;
    timer.cancel();
  }
}

class ProcessResult {
  ProcessResult(this.exitCode, this.stdout, this.stderr, this.truncated);
  final int exitCode;
  final Uint8List stdout;

  /// The last part of it.
  final String stderr;

  /// stdout was longer than asked for.
  final bool truncated;
}

/// [runProcess] for short commands whose output is wanted as a whole.
Future<ProcessResult> collect(
  Sandbox sandbox,
  String command, {
  required Duration timeout,
  String cwd = '/root',
  List<int>? stdin,
  Future<void>? cancelled,
  int maxBytes = 1 << 20,
}) async {
  final out = BytesBuilder();
  var truncated = false;
  var err = <int>[];
  final end = await runProcess(
    sandbox,
    command,
    cwd: cwd,
    stdin: stdin,
    timeout: timeout,
    cancelled: cancelled,
    onStdout: (data) {
      final room = maxBytes - out.length;
      if (data.length > room) truncated = true;
      if (room > 0) out.add(data.sublist(0, math.min(room, data.length)));
    },
    onStderr: (data) {
      err.addAll(data);
      if (err.length > 8000) err = err.sublist(err.length - 4000);
    },
  );
  final text = utf8.decode(err, allowMalformed: true);
  return switch (end.stop) {
    ProcessStop.timeout => ProcessResult(
        -1, out.takeBytes(), 'Timed out.\n$text', truncated),
    ProcessStop.cancelled => ProcessResult(
        -1, out.takeBytes(), 'Stopped by the user.', truncated),
    null => ProcessResult(end.exitCode, out.takeBytes(), text, truncated),
  };
}

/// Turns raw output into what a terminal would show: ANSI sequences are
/// dropped, \r overwrites the line (progress bars), and only the start and the
/// end of very long output are kept.
class TerminalText {
  static const _keep = 16000;
  static const _maxLine = 4000;

  final _head = StringBuffer();
  var _tail = StringBuffer();
  var _left = 0;
  var _line = StringBuffer();
  var _carriageReturn = false;

  /// One per pipe: a UTF-8 character or an escape sequence may be split
  /// between chunks.
  TerminalSink sink() => TerminalSink._(this);

  void _char(int c) {
    if (c == 0x0D) {
      _carriageReturn = true;
    } else if (c == 0x0A) {
      _carriageReturn = false;
      _line.writeCharCode(c);
      _commit();
    } else if (c == 0x08) {
      final s = _line.toString();
      if (s.isNotEmpty) {
        _line = StringBuffer(s.substring(0, s.length - 1));
      }
    } else if (c >= 0x20 || c == 0x09) {
      if (_carriageReturn) {
        _carriageReturn = false;
        _line = StringBuffer();
      }
      _line.writeCharCode(c);
      if (_line.length >= _maxLine) _commit();
    }
  }

  void _commit() {
    var s = _line.toString();
    _line = StringBuffer();
    if (_head.length + s.length <= _keep && _tail.isEmpty && _left == 0) {
      _head.write(s);
      return;
    }
    _tail.write(s);
    if (_tail.length > _keep * 2) {
      final all = _tail.toString();
      var cut = all.length - _keep;
      final newline = all.indexOf('\n', cut);
      if (newline >= 0 && newline < cut + _maxLine) cut = newline + 1;
      _left += cut;
      _tail = StringBuffer(all.substring(cut));
    }
  }

  String text() => [
        _head,
        if (_left > 0) '[... $_left characters left out ...]\n',
        _tail,
        _line,
      ].join();

  /// The newest output, for the live view.
  String tail(int max) {
    var s = '$_tail$_line';
    if (s.length < max) s = '$_head$s';
    if (s.length <= max) return s;
    var start = s.length - max;
    // Not in the middle of a surrogate pair.
    if (s.codeUnitAt(start) & 0xFC00 == 0xDC00) start++;
    return s.substring(start);
  }
}

class TerminalSink {
  TerminalSink._(this._text) {
    _bytes = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(StringConversionSink.fromStringSink(
            _CharSink(_feed)));
  }
  final TerminalText _text;
  late final ByteConversionSink _bytes;

  /// 0 plain, 1 after ESC, 2 in a CSI sequence, 3 in a string (OSC and the
  /// like), 4 after ESC inside a string, 5 one more byte to skip.
  var _state = 0;

  void add(List<int> data) => _bytes.add(data);
  void close() => _bytes.close();

  void _feed(int c) {
    switch (_state) {
      case 0:
        if (c == 0x1B) {
          _state = 1;
        } else {
          _text._char(c);
        }
      case 1:
        _state = switch (c) {
          0x5B => 2, // [
          0x5D || 0x50 || 0x58 || 0x5E || 0x5F => 3, // ] P X ^ _
          0x28 || 0x29 || 0x23 => 5, // ( ) #
          _ => 0,
        };
      case 2:
        if (c >= 0x40 && c <= 0x7E) {
          _state = 0;
        } else if (c < 0x20) {
          _state = 0;
          _text._char(c);
        }
      case 3:
        if (c == 0x07) _state = 0;
        if (c == 0x1B) _state = 4;
      case 4:
        _state = c == 0x5C ? 0 : 3;
      case 5:
        _state = 0;
    }
  }
}

/// Feeds decoded text, rune by rune, to [onRune].
class _CharSink implements StringSink {
  _CharSink(this.onRune);
  final void Function(int) onRune;

  @override
  void write(Object? obj) => '$obj'.runes.forEach(onRune);
  @override
  void writeCharCode(int charCode) => onRune(charCode);
  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) =>
      write(objects.join(separator));
  @override
  void writeln([Object? obj = '']) => write('$obj\n');
}

/// Output without ANSI sequences, for messages taken from a process.
String plainText(List<int> bytes) {
  final text = TerminalText();
  text.sink()
    ..add(bytes)
    ..close();
  return text.text();
}
