/// Turning a protected response body back into plain SSE.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../core/contracts.dart';
import '../l10n/l10n.dart';

typedef Emit = void Function(List<int> bytes);

const maxSseLine = 16 * 1024 * 1024;

abstract class ChunkDecoder {
  /// Set once the authenticated end of the reply has been seen; the rest of
  /// the connection is then dropped.
  bool done = false;

  Future<void> add(List<int> chunk, Emit emit);

  /// The connection ended. Must throw if the reply is incomplete.
  Future<void> close(Emit emit);
}

/// Cancelling the result cancels [source] at once. Anything the decoder throws
/// ends the stream with a [ConfidentialException].
Stream<List<int>> decodeStream(Stream<List<int>> source, ChunkDecoder decoder) {
  late final StreamController<List<int>> out;
  StreamSubscription<List<int>>? input;
  var finished = false;

  void finish([Object? error, StackTrace? stack]) {
    if (finished) return;
    finished = true;
    input?.cancel().ignore();
    if (out.isClosed) return;
    if (error != null) out.addError(error, stack);
    out.close();
  }

  Future<void> run(Future<void> Function() step) async {
    try {
      await step();
    } on ConfidentialException catch (e, s) {
      finish(e, s);
    } catch (_, s) {
      finish(
        ConfidentialException(
          tr('The reply is not authentic or is damaged'),
        ),
        s,
      );
    }
  }

  void emit(List<int> bytes) {
    if (!finished) out.add(bytes);
  }

  out = StreamController<List<int>>(
    onListen: () {
      input = source.listen(
        (chunk) {
          input!.pause();
          run(() => decoder.add(chunk, emit)).then((_) {
            if (decoder.done) finish();
            if (!finished) input!.resume();
          });
        },
        onError: finish,
        onDone: () => run(() => decoder.close(emit)).then((_) => finish()),
        cancelOnError: true,
      );
    },
    onPause: () => input?.pause(),
    onResume: () => input?.resume(),
    onCancel: () {
      finished = true;
      return input?.cancel();
    },
  );
  return out.stream;
}

/// Strict SSE: `data:` lines go to [onData], comments and ids are ignored,
/// anything else is an error.
abstract class SseEventDecoder extends ChunkDecoder {
  final _line = BytesBuilder();

  /// The name given to the current event, for decoders with [namedEvents].
  String event = '';
  bool get namedEvents => false;

  Future<void> onData(String data, Emit emit);

  @override
  Future<void> add(List<int> chunk, Emit emit) async {
    var start = 0;
    for (var i = 0; i < chunk.length && !done; i++) {
      if (chunk[i] != 0x0a) continue;
      _line.add(chunk.sublist(start, i));
      start = i + 1;
      await _take(emit);
    }
    if (done) return;
    _line.add(chunk.sublist(start));
    if (_line.length > maxSseLine) {
      throw ConfidentialException(tr('A line in the reply is too long'));
    }
  }

  @override
  Future<void> close(Emit emit) async {
    if (!done) await _take(emit);
    if (!done) {
      throw ConfidentialException(
        tr('The reply was cut off: the end mark did not arrive'),
      );
    }
  }

  Future<void> _take(Emit emit) async {
    if (_line.length > maxSseLine) {
      throw ConfidentialException(tr('A line in the reply is too long'));
    }
    var line = utf8.decode(_line.takeBytes());
    if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
    if (line.isEmpty) event = '';
    if (line.isEmpty || line.startsWith(':') || line.startsWith('id:')) return;
    if (line.startsWith('retry:')) return;
    if (line.startsWith('event:')) {
      event = line.substring(6).trim();
      if (namedEvents || event != 'error') return;
    }
    if (!line.startsWith('data:')) {
      throw ConfidentialException(
        tr('Unexpected unprotected data in the reply'),
      );
    }
    await onData(line.substring(5).trim(), emit);
  }
}

List<int> sseData(String data) => utf8.encode('data: $data\n\n');
