import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:tabou/core/models.dart';
import 'package:tabou/core/tools.dart';
import 'package:tabou/storage/sqlite_chat_repository.dart';
import 'package:tabou/storage/storage_exceptions.dart';

final _key = Uint8List.fromList(List.generate(32, (i) => i + 1));
final _t = DateTime(2026, 1, 2, 3, 4, 5, 6, 7);

Conversation _chat(String id,
        {String title = '', bool pinned = false, DateTime? updated}) =>
    Conversation(
        id: id,
        title: title,
        createdAt: _t,
        updatedAt: updated ?? _t,
        pinned: pinned);

ChatMessage _msg(String id, String content, {String chat = 'c'}) => ChatMessage(
    id: id,
    conversationId: chat,
    role: MessageRole.user,
    content: content,
    createdAt: _t);

void main() {
  late Directory dir;
  late File file;
  late SqliteChatRepository repo;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('repo');
    file = File('${dir.path}/test.db');
    repo = SqliteChatRepository.open(file, _key, create: true);
  });
  tearDown(() {
    repo.close();
    dir.deleteSync(recursive: true);
  });

  void reopen() {
    repo.close();
    repo = SqliteChatRepository.open(file, _key);
  }

  Directory folder() => SqliteChatRepository.filesFolder(file);

  Future<List<String>> ids([String chat = 'c']) async =>
      [for (final m in await repo.messages(chat)) m.id];

  test('every entity survives a reopen with all fields', () async {
    final conversation = Conversation(
        id: 'c',
        title: 'Заголовок',
        createdAt: _t,
        updatedAt: _t,
        systemPrompt: 'sys',
        model: const ModelRef('p', 'm'),
        pinned: true,
        temperature: 0.5,
        maxTokens: 100);
    final message = ChatMessage(
        id: 'm',
        conversationId: 'c',
        role: MessageRole.assistant,
        content: 'text',
        createdAt: _t,
        reasoning: 'think',
        status: MessageStatus.error,
        error: 'boom',
        modelId: 'model',
        privacy: PrivacyMode.nearE2ee,
        edited: true);
    const provider = ProviderConfig(
        id: 'p',
        name: 'n',
        kind: ApiKind.anthropic,
        baseUrl: 'https://example.com/v1',
        apiKey: 'sk-secret',
        privacy: PrivacyMode.teeAttested,
        models: [ModelInfo(id: 'm', enabled: true, contextLength: 8)]);
    const prompt =
        SystemPrompt(id: 's', name: 'n', content: 'c', isDefault: true);
    const settings = AppSettings(
        theme: AppThemeMode.dark,
        autoLock: Duration(seconds: 5),
        lastModel: ModelRef('p', 'm'));
    await repo.saveConversation(conversation);
    await repo.saveMessage(message);
    await repo.saveProvider(provider);
    await repo.saveSystemPrompt(prompt);
    await repo.saveSettings(settings);
    reopen();

    final c = (await repo.conversations()).single;
    expect([
      c.id, c.title, c.createdAt, c.updatedAt, c.systemPrompt, c.model,
      c.pinned, c.temperature, c.maxTokens, c.preview
    ], [
      'c', 'Заголовок', _t, _t, 'sys', const ModelRef('p', 'm'), //
      true, 0.5, 100, 'text'
    ]);
    final m = (await repo.messages('c')).single;
    expect([
      m.id, m.conversationId, m.role, m.content, m.createdAt, m.reasoning,
      m.status, m.error, m.modelId, m.privacy, m.edited
    ], [
      'm', 'c', MessageRole.assistant, 'text', _t, 'think', //
      MessageStatus.error, 'boom', 'model', PrivacyMode.nearE2ee, true
    ]);
    expect((await repo.providers()).single.toJson(), provider.toJson());
    final s = (await repo.systemPrompts()).single;
    expect([s.id, s.name, s.content, s.isDefault], ['s', 'n', 'c', true]);
    expect((await repo.settings()).toJson(), settings.toJson());
  });

  test('upserts keep order; deleting a chat removes its messages', () async {
    await repo.saveConversation(_chat('c'));
    for (final id in ['z', 'a', 'm']) {
      await repo.saveMessage(_msg(id, id));
    }
    await repo.saveMessage(_msg('z', 'changed'));
    await repo.saveConversation(_chat('c', title: 'renamed'));
    expect(await ids(), ['z', 'a', 'm']);
    expect((await repo.messages('c')).first.content, 'changed');

    await repo.deleteMessage('a');
    expect(await ids(), ['z', 'm']);
    await repo.deleteConversation('c');
    expect(await ids(), isEmpty);
    expect(await repo.conversations(), isEmpty);
  });

  test('pinned first, then newest; preview is one short line', () async {
    await repo.saveConversation(_chat('old'));
    await repo.saveConversation(
        _chat('new', updated: _t.add(const Duration(days: 1))));
    await repo.saveConversation(_chat('pin', pinned: true));
    await repo.saveMessage(_msg('1', 'first', chat: 'old'));
    await repo.saveMessage(
        _msg('2', ' line one\n\nline two ${'x' * 200}', chat: 'old'));
    final list = await repo.conversations();
    expect([for (final c in list) c.id], ['pin', 'new', 'old']);
    expect(list.last.preview, startsWith('line one line two x'));
    expect(list.last.preview.length, 120);
  });

  test('deleteMessagesFrom inclusive and exclusive', () async {
    await repo.saveConversation(_chat('c'));
    await repo.saveConversation(_chat('other'));
    for (final id in ['1', '2', '3', '4']) {
      await repo.saveMessage(_msg(id, id));
    }
    await repo.saveMessage(_msg('5', '5', chat: 'other'));
    await repo.deleteMessagesFrom('c', '3', inclusive: false);
    expect(await ids(), ['1', '2', '3']);
    await repo.deleteMessagesFrom('c', '2', inclusive: true);
    expect(await ids(), ['1']);
    await repo.deleteMessagesFrom('c', '5', inclusive: true);
    await repo.deleteMessagesFrom('c', 'missing', inclusive: true);
    expect(await ids(), ['1']);
    expect(await ids('other'), ['5']);
  });

  test('photos survive edits and reopening, and go with their message',
      () async {
    final secret = utf8.encode('PHOTO-BYTES' * 50);
    ChatImage photo(int width) =>
        ChatImage(bytes: secret, width: width, height: 2);
    await repo.saveConversation(_chat('c').copyWith(thinking: ThinkingMode.on));
    final message = ChatMessage(
        id: 'a',
        conversationId: 'c',
        role: MessageRole.user,
        content: '',
        createdAt: _t,
        images: [photo(1), photo(3)]);
    await repo.saveMessage(message);
    expect((await repo.conversations()).single.preview, 'Фото');
    await repo.saveMessage(message.copyWith(content: 'подпись'));
    reopen();
    final read = (await repo.messages('c')).single;
    expect(read.content, 'подпись');
    expect(read.images.map((i) => (i.width, i.height)), [(1, 2), (3, 2)]);
    expect(read.images.first.bytes, secret);
    final chat = (await repo.conversations()).single;
    expect((chat.preview, chat.thinking), ('подпись', ThinkingMode.on));
    for (final f in dir.listSync().whereType<File>()) {
      expect(latin1.decode(f.readAsBytesSync()), isNot(contains('PHOTO-BYTES')));
    }

    await repo.deleteMessage('a');
    await repo.saveMessage(_msg('a', 'новое'));
    expect((await repo.messages('c')).single.images, isEmpty);
  });

  test('tool calls, results and settings survive reopening', () async {
    await repo.saveConversation(
        _chat('c').copyWith(tools: {ToolGroup.sandbox, ToolGroup.browser}));
    const call = ToolCall(id: '1', name: 'shell', arguments: '{"command":"ls"}');
    await repo.saveMessage(ChatMessage(
        id: 'a',
        conversationId: 'c',
        role: MessageRole.assistant,
        content: 'Смотрю',
        createdAt: DateTime(2026),
        toolCalls: const [call]));
    await repo.saveMessage(ChatMessage(
        id: 'b',
        conversationId: 'c',
        role: MessageRole.tool,
        content: 'secret.txt',
        createdAt: DateTime(2026),
        toolResult:
            const ToolResultInfo(callId: '1', status: ToolStatus.denied)));
    await repo.saveAgentSettings(const AgentSettings(
      rules: {RuleKey.command: RuleChoice.allow},
      instructions: 'По-русски',
      mcpServers: [McpServerConfig(name: 's', command: 'npx s', env: {'A': 'b'})],
    ));
    reopen();
    final chat = (await repo.conversations()).single;
    expect(chat.tools, {ToolGroup.sandbox, ToolGroup.browser});
    expect(chat.preview, 'Смотрю');
    expect(await repo.searchConversations('secret'), isEmpty);
    final [a, b] = await repo.messages('c');
    expect(a.toolCalls.single.toJson(), call.toJson());
    expect((b.toolResult!.callId, b.toolResult!.status),
        ('1', ToolStatus.denied));
    final settings = await repo.agentSettings();
    expect(settings.rule(RuleKey.command), RuleChoice.allow);
    expect(settings.rule(RuleKey.file), RuleChoice.ask);
    expect(settings.mcpServers.single.env, {'A': 'b'});
  });

  test('reactions and events are kept', () async {
    await repo.saveConversation(_chat('bot-1'));
    ChatMessage m(String id, {bool event = false}) => ChatMessage(
        id: id,
        conversationId: 'bot-1',
        role: MessageRole.user,
        content: id,
        createdAt: DateTime(2026),
        isEvent: event);
    await repo.saveMessage(m('a'));
    await repo.saveMessage(m('b', event: true));
    await repo.saveMessage(m('a').copyWith(reaction: () => '👍'));
    reopen();
    final [a, b] = await repo.messages('bot-1');
    expect((a.reaction, a.isEvent, b.reaction, b.isEvent),
        ('👍', false, null, true));
    expect((await repo.conversations()).single.preview, 'a');
  });

  test('pages of a chat, with the photos of that page only', () async {
    await repo.saveConversation(_chat('c'));
    await repo.saveConversation(_chat('other'));
    for (var i = 0; i < 10; i++) {
      await repo.saveMessage(ChatMessage(
          id: 'm$i',
          conversationId: 'c',
          role: MessageRole.user,
          content: '',
          createdAt: _t,
          images: [
            ChatImage(bytes: Uint8List.fromList([i]), width: 1, height: 1)
          ]));
      await repo.saveMessage(_msg('x$i', '', chat: 'other'));
    }
    Future<List<String>> ids({int? limit, String? before}) async => [
          for (final m
              in await repo.messages('c', limit: limit, before: before))
            '${m.id}:${m.images.single.bytes.single}'
        ];
    expect(await ids(limit: 3), ['m7:7', 'm8:8', 'm9:9']);
    expect(await ids(limit: 3, before: 'm7'), ['m4:4', 'm5:5', 'm6:6']);
    expect(await ids(limit: 3, before: 'm1'), ['m0:0']);
    expect(await ids(limit: 3, before: 'm0'), isEmpty);
    expect(await ids(), hasLength(10));
  });

  test('summaries and the size of the context are kept', () async {
    await repo.saveConversation(
        _chat('c').copyWith(compactAt: () => 20000, imageLimit: () => 5));
    await repo.saveMessage(_msg('a', 'привет'));
    await repo.saveMessage(ChatMessage(
        id: 's',
        conversationId: 'c',
        role: MessageRole.user,
        content: 'пересказ',
        createdAt: _t,
        isEvent: true,
        summaryOf: 'a'));
    reopen();
    final chat = (await repo.conversations()).single;
    expect((chat.compactAt, chat.imageLimit, chat.preview),
        (20000, 5, 'привет'));
    expect((await repo.messages('c')).last.summaryOf, 'a');
    expect(await repo.searchConversations('пересказ'), isEmpty);
  });

  test('files of a message are kept and go with it', () async {
    await repo.saveConversation(_chat('c'));
    final m = ChatMessage(
        id: 'm',
        conversationId: 'c',
        role: MessageRole.tool,
        content: 'Sent',
        createdAt: DateTime(2026),
        files: const [
          ChatFile(name: 'a.png', size: 2, width: 4, height: 5),
          ChatFile(name: 'b.zip', size: 1, caption: 'Архив'),
        ],
        toolResult: const ToolResultInfo(callId: '1', status: ToolStatus.ok));
    await repo.saveMessage(m, fileData: [
      await repo.storeFile(Stream.value(Uint8List.fromList([1, 2]))),
      await repo.storeFile(Stream.value(Uint8List.fromList([3]))),
    ]);
    await repo.saveMessage(m);
    reopen();
    final [a, b] = (await repo.messages('c')).single.files;
    expect((a.name, a.width, a.height), ('a.png', 4, 5));
    expect((b.name, b.size, b.isImage), ('b.zip', 1, false));
    expect((a.caption, b.caption), ('', 'Архив'));
    expect(await repo.fileData('m', 1), [3]);
    await repo.deleteMessage('m');
    expect(await repo.fileData('m', 0), isNull);
    expect(folder().listSync(), isEmpty);
  });

  test('large files are stored encrypted, in parts and apart', () async {
    await repo.saveConversation(_chat('c'));
    final part = Uint8List.fromList(
        List.generate(3 << 20, (i) => 'SECRET-TEXT '.codeUnitAt(i % 12)));
    final stored = await repo.storeFile(Stream.fromIterable([
      for (var i = 0; i < 20; i++) part,
    ]));
    expect((stored.size, stored.head.length), (60 << 20, 1 << 20));
    final before = file.lengthSync();
    await repo.saveMessage(
        ChatMessage(
            id: 'm',
            conversationId: 'c',
            role: MessageRole.user,
            content: '',
            createdAt: _t,
            files: [ChatFile(name: 'big', size: stored.size)]),
        fileData: [stored]);
    expect(file.lengthSync(), lessThan(before + (1 << 20)));
    final lost = await repo.storeFile(Stream.value(part));
    final unused = await repo.storeFile(Stream.value(part));
    await repo.discardFile(unused);
    expect(folder().listSync(), hasLength(2));
    expect(lost.id, isNot(stored.id));
    reopen();
    final kept = folder().listSync().single as File;
    final start = latin1.decode(kept.readAsBytesSync().sublist(0, 4 << 20));
    expect(start.contains('SECRET'), isFalse);
    expect(start.startsWith('SQLite format 3'), isFalse);
    var size = 0;
    await for (final p in (await repo.openFile('m', 0))!) {
      expect(p.length, lessThanOrEqualTo(1 << 20));
      size += p.length;
    }
    expect(size, 60 << 20);

    await expectLater(
        repo.storeFile(() async* {
          yield part;
          throw const FormatException();
        }()),
        throwsFormatException);
    expect(folder().listSync(), hasLength(1));
    await repo.deleteConversation('c');
    expect(folder().listSync(), isEmpty);
  });

  test('files of version 9 stay readable', () async {
    await repo.saveConversation(_chat('c'));
    await repo.saveMessage(_msg('m', ''));
    repo.close();
    final hex = [for (final b in _key) b.toRadixString(16).padLeft(2, '0')];
    sqlite3.open(file.path)
      ..execute('PRAGMA key = "x\'${hex.join()}\'"')
      ..execute('ALTER TABLE files DROP COLUMN store_id')
      ..execute('ALTER TABLE files DROP COLUMN store_key')
      ..execute('INSERT INTO files(message_id, position, name, size, data) '
          "VALUES('m', 0, 'a', 2, x'0102')")
      ..userVersion = 9
      ..close();
    repo = SqliteChatRepository.open(file, _key);
    expect(await repo.fileData('m', 0), [1, 2]);
    expect((await repo.messages('c')).single.files.single.name, 'a');
  });

  test('a database of version 1 is upgraded in place', () async {
    await repo.saveConversation(_chat('c', title: 'Старый'));
    await repo.saveMessage(_msg('a', 'текст'));
    repo.close();
    final hex = [for (final b in _key) b.toRadixString(16).padLeft(2, '0')];
    sqlite3.open(file.path)
      ..execute('PRAGMA key = "x\'${hex.join()}\'"')
      ..execute('DROP TABLE files')
      ..execute('DROP TABLE images')
      ..execute('ALTER TABLE conversations DROP COLUMN thinking')
      ..execute('ALTER TABLE conversations DROP COLUMN tools')
      ..execute('ALTER TABLE messages DROP COLUMN tool')
      ..execute('ALTER TABLE messages DROP COLUMN reaction')
      ..execute('ALTER TABLE messages DROP COLUMN event')
      ..execute('ALTER TABLE messages DROP COLUMN summary_of')
      ..execute('ALTER TABLE conversations DROP COLUMN compact_at')
      ..execute('ALTER TABLE conversations DROP COLUMN image_limit')
      ..userVersion = 1
      ..close();
    repo = SqliteChatRepository.open(file, _key);
    final chat = (await repo.conversations()).single;
    expect((chat.title, chat.thinking), ('Старый', ThinkingMode.auto));
    expect((await repo.messages('c')).single.content, 'текст');
    reopen();
    expect(await ids(), ['a']);
  });

  test('orchestrator chats of version 8 become chats with subagents',
      () async {
    await repo.saveConversation(_chat('c'));
    await repo.saveConversation(_chat('bot-1'));
    await repo.saveConversation(
        _chat('bot-2').copyWith(tools: {ToolGroup.sandbox}));
    await repo.saveMessage(_msg('a', 'текст', chat: 'bot-1'));
    repo.close();
    final hex = [for (final b in _key) b.toRadixString(16).padLeft(2, '0')];
    sqlite3.open(file.path)
      ..execute('PRAGMA key = "x\'${hex.join()}\'"')
      ..execute('INSERT INTO settings(key, json) VALUES(?, ?)', [
        'agent',
        '{"persona":"Тебя зовут Макс","lastTools":["browser"]}',
      ])
      ..execute('ALTER TABLE files DROP COLUMN store_id')
      ..execute('ALTER TABLE files DROP COLUMN store_key')
      ..userVersion = 8
      ..close();
    repo = SqliteChatRepository.open(file, _key);
    for (var i = 0; i < 2; i++) {
      final tools = {
        for (final c in await repo.conversations()) c.id: c.tools,
      };
      expect(tools, {
        'c': <ToolGroup>{},
        'bot-1': {ToolGroup.agents},
        'bot-2': {ToolGroup.sandbox, ToolGroup.agents},
      });
      expect((await repo.messages('bot-1')).single.content, 'текст');
      final prompt = (await repo.systemPrompts()).single;
      expect((prompt.name, prompt.content, prompt.isDefault),
          ('Личность', 'Тебя зовут Макс', false));
      expect((await repo.agentSettings()).lastTools, {ToolGroup.browser});
      reopen();
    }
  });

  test('search is case-insensitive for Cyrillic and literal', () async {
    await repo.saveConversation(_chat('t', title: 'Рецепт БОРЩА'));
    await repo.saveConversation(_chat('b', title: 'other'));
    await repo.saveMessage(_msg('1', 'Съешь ЁЖика на 100%_сразу', chat: 'b'));
    Future<List<String>> find(String q) async =>
        [for (final c in await repo.searchConversations(q)) c.id];
    expect(await find('борщ'), ['t']);
    expect(await find('ёжИК'), ['b']);
    expect(await find('100%_'), ['b']);
    expect(await find('%'), ['b']);
    expect(await find('_а'), isEmpty);
    expect(await find(r"\' OR 1=1 --"), isEmpty);
    expect(await find(' '), hasLength(2));
  });

  test('only one default system prompt; order is kept', () async {
    await repo.saveSystemPrompt(
        const SystemPrompt(id: 'a', name: 'a', content: '', isDefault: true));
    await repo.saveSystemPrompt(
        const SystemPrompt(id: 'b', name: 'b', content: '', isDefault: true));
    await repo.saveSystemPrompt(
        const SystemPrompt(id: 'a', name: 'a2', content: ''));
    final list = await repo.systemPrompts();
    expect([for (final p in list) '${p.name}${p.isDefault}'],
        ['a2false', 'btrue']);
    await repo.deleteSystemPrompt('a');
    expect(await repo.systemPrompts(), hasLength(1));
  });

  test('providers keep insertion order across updates', () async {
    ProviderConfig provider(String id, String name) => ProviderConfig(
        id: id, name: name, kind: ApiKind.openai, baseUrl: 'https://x/v1');
    await repo.saveProvider(provider('z', '1'));
    await repo.saveProvider(provider('a', '2'));
    await repo.saveProvider(provider('z', '3'));
    expect([for (final p in await repo.providers()) p.name], ['3', '2']);
    await repo.deleteProvider('z');
    expect([for (final p in await repo.providers()) p.id], ['a']);
  });

  test('neither the database nor the WAL holds plaintext', () async {
    const marker = 'PLAINTEXT-MARKER-7f3a';
    await repo.saveConversation(_chat('c', title: marker));
    await repo.saveMessage(_msg('1', marker * 50));
    final wal = File('${file.path}-wal');
    expect(wal.lengthSync(), greaterThan(0));
    void check(File f) {
      final text = latin1.decode(f.readAsBytesSync());
      expect(text, isNot(contains(marker)), reason: f.path);
      expect(text, isNot(contains('SQLite format 3')), reason: f.path);
    }

    check(file);
    check(wal);
    repo.close();
    check(file);
  });

  test('a wrong key is rejected and leaves the file usable', () async {
    await repo.saveConversation(_chat('c'));
    repo.close();
    final wrong = Uint8List.fromList(List.filled(32, 9));
    expect(() => SqliteChatRepository.open(file, wrong),
        throwsA(isA<VaultCorruptedException>()));
    repo = SqliteChatRepository.open(file, _key);
    expect(await repo.conversations(), hasLength(1));
  });

  test('errors are sanitised; a closed repository refuses work', () async {
    await expectLater(
        repo.saveMessage(_msg('1', 'secret text', chat: 'nope')),
        throwsA(isA<StorageException>().having(
            (e) => '$e', 'text', isNot(contains('secret text')))));
    repo.close();
    await expectLater(
        repo.conversations(), throwsA(isA<StorageException>()));
  });
}
