import 'dart:typed_data';

import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/core/tools.dart';
import 'package:tabou/state/background_work.dart';

/// In-memory stand-ins for widget and state tests.
class FakeVault implements Vault {
  FakeVault({this.status = VaultStatus.open, this.passphrase});
  final repo = FakeRepository();
  String? passphrase;
  @override
  VaultStatus status;
  @override
  ChatRepository? get repository =>
      status == VaultStatus.locked ? null : repo;
  @override
  Future<void> initialize() async {}
  @override
  Future<void> unlock(String p) async {
    if (p != passphrase) throw const WrongPassphraseException();
    status = VaultStatus.unlocked;
  }

  @override
  Future<bool> checkPassphrase(String p) async => p == passphrase;

  @override
  Future<void> lock() async {
    if (passphrase != null) status = VaultStatus.locked;
  }

  @override
  Future<void> setPassphrase(String p) async {
    passphrase = p;
    status = VaultStatus.unlocked;
  }

  @override
  Future<void> removePassphrase() async {
    passphrase = null;
    status = VaultStatus.open;
  }

  @override
  Future<void> wipe() async {
    repo._clear();
    await removePassphrase();
  }
}

class FakeRepository implements ChatRepository {
  final _conversations = <String, Conversation>{};
  final _messages = <String, ChatMessage>{};
  final _providers = <String, ProviderConfig>{};
  final _prompts = <String, SystemPrompt>{};
  var _settings = const AppSettings();
  void _clear() {
    _conversations.clear();
    _messages.clear();
    _providers.clear();
    _prompts.clear();
    _settings = const AppSettings();
  }

  @override
  Future<List<Conversation>> conversations() async => [
        for (final c in _conversations.values)
          c.copyWith(
              preview: _messages.values
                      .where((m) => m.conversationId == c.id)
                      .lastOrNull
                      ?.content ??
                  ''),
      ]..sort((a, b) => a.pinned != b.pinned
          ? (a.pinned ? -1 : 1)
          : b.updatedAt.compareTo(a.updatedAt));
  @override
  Future<List<Conversation>> searchConversations(String query) async {
    final q = query.toLowerCase();
    return [
      for (final c in await conversations())
        if (c.title.toLowerCase().contains(q) ||
            _messages.values.any((m) =>
                m.conversationId == c.id &&
                m.content.toLowerCase().contains(q)))
          c,
    ];
  }

  @override
  Future<void> saveConversation(Conversation c) async =>
      _conversations[c.id] = c;
  @override
  Future<void> deleteConversation(String id) async {
    _conversations.remove(id);
    _messages.removeWhere((_, m) => m.conversationId == id);
  }

  @override
  Future<List<ChatMessage>> messages(String id,
      {int? limit, String? before}) async {
    var all = [
      for (final m in _messages.values)
        if (m.conversationId == id) m
    ];
    if (before != null) all = all.takeWhile((m) => m.id != before).toList();
    return limit == null || all.length <= limit
        ? all
        : all.sublist(all.length - limit);
  }
  @override
  Future<void> saveMessage(ChatMessage m,
      {List<StoredFile> fileData = const []}) async {
    _messages[m.id] = m;
    for (final (i, data) in fileData.indexed) {
      _files[(m.id, i)] = stored[data.id]!;
    }
  }

  final _files = <(String, int), Uint8List>{};
  final stored = <String, Uint8List>{};
  @override
  Future<StoredFile> storeFile(Stream<Uint8List> data) async {
    final bytes = BytesBuilder();
    await data.forEach(bytes.add);
    return store(bytes.takeBytes());
  }

  StoredFile store(List<int> data) {
    final bytes = Uint8List.fromList(data);
    final id = 'stored-${stored.length}';
    stored[id] = bytes;
    return StoredFile(
        id: id, key: Uint8List(32), size: bytes.length, head: bytes);
  }

  @override
  Future<void> discardFile(StoredFile file) async => stored.remove(file.id);
  @override
  Future<Stream<Uint8List>?> openFile(String messageId, int position) async =>
      switch (_files[(messageId, position)]) {
        final data? => Stream.value(data),
        null => null,
      };
  @override
  Future<Uint8List?> fileData(String messageId, int position) async =>
      _files[(messageId, position)];
  @override
  Future<void> deleteMessage(String id) async => _messages.remove(id);
  @override
  Future<void> deleteMessagesFrom(String conversationId, String messageId,
      {required bool inclusive}) async {
    final all = await messages(conversationId);
    final i = all.indexWhere((m) => m.id == messageId);
    if (i < 0) return;
    for (final m in all.skip(inclusive ? i : i + 1)) {
      _messages.remove(m.id);
    }
  }

  @override
  Future<List<ProviderConfig>> providers() async =>
      _providers.values.toList();
  @override
  Future<void> saveProvider(ProviderConfig p) async => _providers[p.id] = p;
  @override
  Future<void> deleteProvider(String id) async => _providers.remove(id);
  @override
  Future<List<SystemPrompt>> systemPrompts() async =>
      _prompts.values.toList();
  @override
  Future<void> saveSystemPrompt(SystemPrompt p) async {
    if (p.isDefault) {
      _prompts.updateAll((_, v) => v.copyWith(isDefault: false));
    }
    _prompts[p.id] = p;
  }

  @override
  Future<void> deleteSystemPrompt(String id) async => _prompts.remove(id);
  @override
  Future<AppSettings> settings() async => _settings;
  @override
  Future<void> saveSettings(AppSettings s) async => _settings = s;
  var agent = const AgentSettings();
  @override
  Future<AgentSettings> agentSettings() async => agent;
  @override
  Future<void> saveAgentSettings(AgentSettings s) async => agent = s;
}

/// Replays [events]; an [Exception] in the list is thrown as a stream error.
class FakeChatService implements ChatService {
  List<Object> events = const [TextDelta('Привет'), TextDelta('!')];

  /// Answers instead of [script] and [events].
  Stream<ChatEvent> Function(ChatRequest r)? respond;

  /// Used up first, one per request.
  List<List<Object>> script = [];
  Duration delay = Duration.zero;
  List<ModelInfo> models = const [
    ModelInfo(id: 'model-a'),
    ModelInfo(id: 'model-b'),
  ];
  final requests = <ChatRequest>[];
  final providers = <ProviderConfig>[];
  @override
  Stream<ChatEvent> send(ProviderConfig p, ChatRequest r) async* {
    requests.add(r);
    providers.add(p);
    if (respond case final f?) {
      yield* f(r);
      return;
    }
    for (final e in script.isEmpty ? events : script.removeAt(0)) {
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      if (e is ChatEvent) {
        yield e;
      } else {
        throw e;
      }
    }
  }

  @override
  Future<List<ModelInfo>> fetchModels(ProviderConfig p) async => models;
  @override
  Future<AttestationReport> verify(ProviderConfig p, String modelId) async =>
      AttestationReport(
        mode: p.privacy,
        modelId: modelId,
        verifiedAt: DateTime.now(),
        hardware: 'Intel TDX',
        keyFingerprint: 'ab' * 32,
        checks: const [
          AttestationCheck('Подпись Intel TDX', CheckStatus.passed),
          AttestationCheck('Измерения кода', CheckStatus.skipped,
              'Нет эталонных значений'),
        ],
      );
}

/// For tests without a Flutter binding.
class NoBackgroundWork implements BackgroundWork {
  @override
  void begin(String id) {}
  @override
  void end(String id) {}
  @override
  void needsUser() {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}
