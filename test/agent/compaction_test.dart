import 'dart:async';
import 'dart:typed_data';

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

  ChatMessage shown(String id, int pictures) => m(id, MessageRole.user, '')
      .copyWith(images: [
    for (var i = 0; i < pictures; i++)
      ChatImage(bytes: Uint8List.fromList([i]), width: 1, height: 1),
  ]);

  test('only the newest pictures are kept', () {
    final all = [
      shown('a', 2),
      m('b', MessageRole.assistant, 'ок'),
      shown('c', 2),
      shown('d', 1),
    ];
    List<int> left(int? limit) =>
        [for (final x in forgetImages(all, limit)) x.images.length];
    expect(left(null), [2, 0, 2, 1]);
    expect(left(5), [2, 0, 2, 1]);
    expect(left(2), [0, 0, 1, 1]);
    expect(left(1), [0, 0, 0, 1]);
    final cut = forgetImages(all, 2);
    expect(cut[0].isEmpty, isFalse);
    expect(cut[0].content, contains('2 older picture(s)'));
    expect(cut[2].images.single.bytes.single, 1);
    expect([for (final x in forgetImages(all.sublist(0, 3), 1)) x.images.length],
        [0, 0, 2]);
  });

  test('keeps the chosen number of messages and never splits a step', () {
    final all = [
      m('u0', MessageRole.user, long),
      m('a0', MessageRole.assistant, long),
      m('u1', MessageRole.user, 'сделай'),
      m('a1', MessageRole.assistant, '',
          calls: [const ToolCall(id: '1', name: 'shell', arguments: '{}')]),
      m('t1', MessageRole.tool, long, answers: '1'),
      m('a2', MessageRole.assistant, 'готово'),
    ];
    expect(cutKeeping(all, 0), 6);
    expect(cutKeeping(all, 1), 5);
    expect(cutKeeping(all, 2), 2);
    expect(cutKeeping(all, 3), 1);
    expect(cutKeeping(all, 4), isNull);
    expect(cutKeeping(all, 100), isNull);
    expect(cutKeeping(all.sublist(2, 4), 0), isNull);
    expect(cutKeeping(const [], 0), isNull);
  });

  test('the overview adds up to what is sent', () {
    final all = [
      m('u', MessageRole.user, long),
      shown('p', 3),
      m('a', MessageRole.assistant, 'смотрю',
          calls: [const ToolCall(id: '1', name: 'shell', arguments: '{}')]),
      m('t', MessageRole.tool, long, answers: '1'),
    ];
    const tools = [ToolSpec(name: 'shell', description: 'x', schema: {})];
    final usage = measureContext(all,
        systemPrompt: 'Будь краток', tools: tools, imageLimit: 5);
    expect((usage.images, usage.allImages), (3, 3));
    expect(usage.tokens[ContextPart.images], 4500);
    expect(usage.tokens[ContextPart.results], greaterThan(900));
    expect(
        usage.total,
        overheadTokens('Будь краток', tools) +
            all.fold(0, (sum, x) => sum + messageTokens(x)));
    final less = measureContext([...all, shown('q', 1)],
        systemPrompt: '', tools: const [], imageLimit: 2);
    expect((less.images, less.allImages), (2, 4));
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
