import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/agent/compaction.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/core/tools.dart';

void main() {
  ChatMessage m(String id, MessageRole role, String text,
          {List<ToolCall> calls = const [], String? answers}) =>
      ChatMessage(
          id: id,
          conversationId: 'c',
          role: role,
          content: text,
          createdAt: DateTime(2026),
          toolCalls: calls,
          toolResult: answers == null
              ? null
              : ToolResultInfo(callId: answers, status: ToolStatus.ok));
  // About 1000 tokens.
  final long = 'word ' * 700;
  final asked = <String>[];
  Future<String?> ask(String system, String text) async {
    asked.add(text);
    return 'Пересказ ${asked.length}';
  }

  Future<ChatMessage?> run(Compactor c, List<ChatMessage> all,
          {int? limit = 10000, int overhead = 0}) =>
      c.run(all,
          conversationId: 'c',
          id: 's${asked.length}',
          overhead: overhead,
          limit: limit,
          ask: ask);

  setUp(asked.clear);

  test('the size follows the choice and the model', () {
    expect(compactLimit(), defaultCompactAt);
    expect(compactLimit(contextLength: 32000), 24000);
    expect(compactLimit(chosen: 20000, contextLength: 1000000), 20000);
    expect(compactLimit(chosen: 0, contextLength: 8000), isNull);
  });

  test('compresses the older part once it is too long, and again later',
      () async {
    final all = [
      for (var i = 0; i < 6; i++) ...[
        m('u$i', MessageRole.user, 'вопрос $i $long'),
        m('a$i', MessageRole.assistant, 'ответ $i $long'),
      ],
      m('last', MessageRole.user, 'и что дальше?'),
    ];
    final c = Compactor();
    expect(await run(c, all.sublist(0, 4)), isNull);
    expect(await run(c, all, limit: null), isNull);
    final summary = (await run(c, all))!;
    expect(summary.isEvent, isTrue);
    expect(asked.join(), contains('вопрос 0'));
    expect(asked.join(), isNot(contains('и что дальше')));

    final next = sinceSummary([...all, summary]);
    expect(next.first.content, contains('<summary>'));
    expect(next.first.content, contains('Пересказ'));
    expect(next.last.id, 'last');
    expect(next.length, lessThan(5));
    expect(next.map((x) => x.id).toSet(), hasLength(next.length));
    // Now it fits.
    expect(await run(c, [...all, summary]), isNull);

    // Much more later the old summary goes into the new one.
    asked.clear();
    final more = [
      ...all,
      summary,
      for (var i = 0; i < 10; i++)
        m('n$i', i.isEven ? MessageRole.assistant : MessageRole.user, long),
    ];
    final second = (await run(c, more))!;
    expect(asked.first, contains('Пересказ'));
    expect(asked.first, isNot(contains('вопрос 0')));
    expect(sinceSummary([...more, second]).where((x) => x.summaryOf != null),
        hasLength(1));
  });

  test('a call stays with its results', () async {
    final all = [
      m('u', MessageRole.user, 'сделай'),
      for (var i = 0; i < 12; i++) ...[
        m('a$i', MessageRole.assistant, '',
            calls: [ToolCall(id: '$i', name: 'shell', arguments: '{}')]),
        m('t$i', MessageRole.tool, long, answers: '$i'),
      ],
    ];
    final summary = (await run(Compactor(), all))!;
    final next = sinceSummary([...all, summary]).skip(1).toList();
    expect(next.first.role, MessageRole.assistant);
    expect(next.last.id, 't11');
    expect(beginsInsideStep(next), isFalse);
  });

  test('nothing worth compressing is left alone', () async {
    final one = [
      m('u', MessageRole.user, 'привет'),
      m('a', MessageRole.assistant, 'привет'),
      m('huge', MessageRole.user, long * 20),
    ];
    expect(await run(Compactor(), one), isNull);
    // Instructions that fill the limit must not cause it at every step.
    expect(
        await run(Compactor(), one.sublist(0, 2), overhead: 12000), isNull);
    expect(asked, isEmpty);
  });

  test('a failure is not repeated at every step; an overflow tries again',
      () async {
    final all = [
      for (var i = 0; i < 8; i++)
        m('$i', i.isEven ? MessageRole.user : MessageRole.assistant, long * 2),
    ];
    var calls = 0;
    Future<ChatMessage?> go(Compactor c, {bool fail = true}) => c.run(all,
            conversationId: 'c',
            id: 's',
            overhead: 0,
            limit: 10000, ask: (_, _) async {
          calls++;
          if (fail) throw const ProviderException('Нет сети');
          return 'ок';
        });
    final c = Compactor();
    expect(await go(c), isNull);
    expect(await go(c), isNull);
    expect(calls, 1);
    expect(c.overflowed(16000), isTrue);
    expect(await go(c, fail: false), isNotNull);
    expect(c.overflowed(16000), isFalse);
  });

  test('tells an overflow from other refusals', () {
    for (final text in [
      "This model's maximum context length is 8192 tokens.",
      'prompt is too long: 210000 tokens > 200000 maximum',
      'the request exceeds the available context size',
    ]) {
      expect(isOverflow(ProviderException(text, statusCode: 400)), isTrue,
          reason: text);
    }
    expect(isOverflow(const ProviderException('bad key', statusCode: 401)),
        isFalse);
    expect(
        isOverflow(const ProviderException('Image unsupported',
            statusCode: 400)),
        isFalse);
  });

  test('stopping ends the request', () async {
    final stop = Completer<void>();
    final reply = StreamController<ChatEvent>();
    final text = collectText(reply.stream, stop.future);
    reply.add(const TextDelta('a'));
    stop.complete();
    expect(await text, isNull);
  });
}
