import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/providers/providers.dart';
import 'package:tabou/providers/sse.dart';

List<(String, String)> _decode(List<List<int>> chunks) {
  final sse = SseDecoder();
  final out = <SseEvent>[];
  final sink = const Utf8Decoder().startChunkedConversion(
      _Collect((s) => out.addAll(sse.add(s))));
  for (final c in chunks) {
    sink.add(c);
  }
  sink.close();
  out.addAll(sse.close());
  return [for (final e in out) (e.event, e.data)];
}

class _Collect implements Sink<String> {
  _Collect(this.onData);
  final void Function(String) onData;
  @override
  void add(String data) => onData(data);
  @override
  void close() {}
}

void main() {
  test('any chunking gives the same events', () {
    final bytes = utf8.encode(': ping\r\n\r\n'
        'event: a\r\ndata:Привет 👋\r\ndata: мир\r\n\r\n'
        'data:  two spaces\n\n'
        'id: 1\ndata: cr\r\r'
        'data: tail');
    const expected = [
      ('a', 'Привет 👋\nмир'),
      ('', ' two spaces'),
      ('', 'cr'),
      ('', 'tail'),
    ];
    expect(_decode([bytes]), expected);
    expect(_decode([for (final b in bytes) [b]]), expected);
    for (var i = 1; i < bytes.length; i++) {
      expect(_decode([bytes.sublist(0, i), bytes.sublist(i)]), expected);
    }
  });

  test('buffers are bounded', () {
    expect(() => SseDecoder(maxEventLength: 8).add('data: 123456789'),
        throwsA(isA<SseOverflowException>()));
    final sse = SseDecoder(maxEventLength: 16);
    expect(() {
      for (var i = 0; i < 10; i++) {
        sse.add('data: 1234\n');
      }
    }, throwsA(isA<SseOverflowException>()));
  });

  test('URL validation', () {
    const ok = [
      'https://api.openai.com/v1',
      '  https://api.openai.com/v1/  ',
      'http://localhost:11434/v1',
      'http://127.0.0.1:8080',
      'http://[::1]:8080/v1',
      'http://10.0.2.2:1234/v1',
      'http://192.168.1.5',
      'http://172.31.0.1',
      'http://169.254.1.1',
      'http://[fe80::1]/v1',
      'http://mybox.local:8000',
      'http://nas:8000/v1',
    ];
    const bad = [
      '',
      'api.openai.com/v1',
      'ftp://host',
      'https://',
      'http://api.openai.com/v1',
      'http://8.8.8.8',
      'http://172.32.0.1',
      'http://192.169.0.1',
      'http://134744072',
      'http://0x08080808',
      'http://10.0.0.1.evil.com',
      'http://localhost.evil.com',
      'https://user:pass@example.com/v1',
      'http://localhost@evil.com',
      'https://example.com/v1?key=1',
      'https://exa mple.com',
      'https://example.com:99999',
    ];
    for (final u in ok) {
      expect(validateBaseUrl(u), isNull, reason: u);
    }
    for (final u in bad) {
      expect(validateBaseUrl(u), isNotNull, reason: u);
    }
  });

  test('URL normalization', () {
    const cases = {
      ' https://a.com/v1/ ': 'https://a.com/v1',
      'https://a.com/v1/chat/completions': 'https://a.com/v1',
      'https://a.com/v1/messages/': 'https://a.com/v1',
      'https://a.com/v1/models//': 'https://a.com/v1',
      'https://models/v1': 'https://models/v1',
      'http://models': 'http://models',
    };
    cases.forEach((i, o) => expect(normalizeBaseUrl(i), o, reason: i));
  });

  test('presets are valid', () {
    for (final p in providerPresets.where((p) => p.baseUrl.isNotEmpty)) {
      expect(validateBaseUrl(p.baseUrl), isNull, reason: p.name);
      expect(normalizeBaseUrl(p.baseUrl), p.baseUrl);
    }
  });
}
