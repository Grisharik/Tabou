class SseEvent {
  const SseEvent(this.data, [this.event = '']);
  final String data;
  final String event;
}

class SseOverflowException implements Exception {
  const SseOverflowException();
}

/// Incremental server-sent events parser. Feed it decoded text in any
/// chunking; bytes must be UTF-8 decoded with a chunk-aware decoder first.
class SseDecoder {
  SseDecoder({this.maxEventLength = 4 * 1024 * 1024});

  /// Upper bound for one line and for one event, in UTF-16 units.
  final int maxEventLength;

  final _line = StringBuffer();
  final _data = <String>[];
  var _dataLength = 0;
  var _event = '';
  var _skipLf = false;

  List<SseEvent> add(String chunk) {
    final out = <SseEvent>[];
    var start = 0;
    for (var i = 0; i < chunk.length; i++) {
      final c = chunk.codeUnitAt(i);
      if (_skipLf) {
        _skipLf = false;
        if (c == 0x0a) {
          start = i + 1;
          continue;
        }
      }
      if (c == 0x0a || c == 0x0d) {
        _append(chunk.substring(start, i));
        _endLine(out);
        start = i + 1;
        _skipLf = c == 0x0d;
      }
    }
    _append(chunk.substring(start));
    return out;
  }

  /// Flushes an event the server did not terminate with a blank line.
  List<SseEvent> close() {
    final out = <SseEvent>[];
    if (_line.isNotEmpty) _endLine(out);
    _dispatch(out);
    return out;
  }

  void _append(String part) {
    if (_line.length + part.length > maxEventLength) {
      throw const SseOverflowException();
    }
    _line.write(part);
  }

  void _endLine(List<SseEvent> out) {
    final line = _line.toString();
    _line.clear();
    if (line.isEmpty) return _dispatch(out);
    final colon = line.indexOf(':');
    if (colon == 0) return; // comment / keep-alive
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    if (field == 'data') {
      _dataLength += value.length + 1;
      if (_dataLength > maxEventLength) throw const SseOverflowException();
      _data.add(value);
    } else if (field == 'event') {
      _event = value;
    }
  }

  void _dispatch(List<SseEvent> out) {
    if (_data.isNotEmpty) out.add(SseEvent(_data.join('\n'), _event));
    _data.clear();
    _dataLength = 0;
    _event = '';
  }
}
