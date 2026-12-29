import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../agent/agent_providers.dart';
import '../agent/agent_team.dart';
import '../agent/agent_tool.dart';
import '../agent/browser/browser.dart';
import '../agent/team_prompt.dart';
import '../agent/team_tools.dart';
import '../agent/compaction.dart';
import '../agent/prompt.dart';
import '../agent/sandbox/chat_files.dart';
import '../agent/sandbox/sandbox.dart';
import '../agent/sandbox/sandbox_tools.dart';
import '../core/contracts.dart';
import '../core/models.dart';
import '../core/tools.dart';
import '../l10n/l10n.dart';
import '../providers/providers.dart';
import '../storage/storage_exceptions.dart';
import 'agent_state.dart';
import 'background_work.dart';
import 'file_picker.dart';

const _uuid = Uuid();
String newId() => _uuid.v4();

/// Overridden in main() and in tests.
final vaultProvider = Provider<Vault>((_) => throw UnimplementedError());
final chatServiceProvider =
    Provider<ChatService>((_) => throw UnimplementedError());

/// Replies being generated right now, keyed by conversation id. Lets us stop
/// and flush them before the database goes away.
final activeRepliesProvider = Provider((_) => ActiveReplies());

class ActiveReplies {
  final _stops = <String, Future<void> Function()>{};
  final _uploads = <Object, (String, void Function())>{};
  void register(String conversationId, Future<void> Function() stop) =>
      _stops[conversationId] = stop;
  void unregister(String conversationId) {
    if (_stops.remove(conversationId) != null) _checkIdle();
  }

  void Function() registerUpload(
      String conversationId, void Function() stop) {
    final key = Object();
    _uploads[key] = (conversationId, stop);
    return () {
      if (_uploads.remove(key) != null) _checkIdle();
    };
  }

  void _checkIdle() {
    if (_stops.isEmpty && _uploads.isEmpty) onIdle?.call();
  }

  /// Called when the last reply has ended.
  void Function()? onIdle;
  Iterable<String> get running => {
        ..._stops.keys,
        for (final (id, _) in _uploads.values) id,
      };
  Future<void> stop(String conversationId) async =>
      _stops[conversationId]?.call();
  Future<void> stopAll() async {
    for (final (_, stop) in _uploads.values.toList()) {
      stop();
    }
    for (final s in _stops.values.toList()) {
      await s();
    }
  }
}

// ------------------------------------------------------------------ vault

final vaultStatusProvider =
    NotifierProvider<VaultController, VaultStatus>(VaultController.new);

class VaultController extends Notifier<VaultStatus> {
  Vault get _vault => ref.read(vaultProvider);

  @override
  VaultStatus build() => ref.watch(vaultProvider).status;

  Future<void> unlock(String passphrase) async {
    if (ref.read(screenLockProvider)) {
      if (!await _vault.checkPassphrase(passphrase)) {
        throw const WrongPassphraseException();
      }
      // The work may have ended meanwhile, and the vault closed with it.
      if (_vault.status == VaultStatus.unlocked) {
        ref.read(screenLockProvider.notifier).set(false);
        return;
      }
    }
    await _vault.unlock(passphrase);
    _refresh();
  }

  /// Asks for the passphrase again but lets running work go on. The vault
  /// itself closes as soon as the work is done.
  Future<void> lockScreen() async {
    final active = ref.read(activeRepliesProvider);
    if (_vault.status != VaultStatus.unlocked || active.running.isEmpty) {
      return lock();
    }
    active.onIdle = () {
      active.onIdle = null;
      if (ref.read(screenLockProvider)) unawaited(lock());
    };
    ref.read(screenLockProvider.notifier).set(true);
  }

  Future<void> lock() async {
    if (_vault.status != VaultStatus.unlocked) return;
    await ref.read(activeRepliesProvider).stopAll();
    // Hide the UI first, so nothing queries a closed database.
    state = VaultStatus.locked;
    ref.read(screenLockProvider.notifier).set(false);
    await _vault.lock();
    _refresh();
  }

  Future<bool> checkPassphrase(String passphrase) =>
      _vault.checkPassphrase(passphrase);

  Future<void> setPassphrase(String passphrase) async {
    await _vault.setPassphrase(passphrase);
    _refresh();
  }

  Future<void> removePassphrase() async {
    await _vault.removePassphrase();
    _refresh();
  }

  Future<void> wipe() async {
    await ref.read(activeRepliesProvider).stopAll();
    await _vault.wipe();
    _refresh();
    ref
      ..invalidate(repositoryProvider)
      ..invalidate(settingsProvider)
      ..invalidate(agentSettingsProvider)
      ..invalidate(providersProvider)
      ..invalidate(systemPromptsProvider)
      ..invalidate(conversationsProvider);
  }

  void _refresh() => state = _vault.status;
}

/// The app shows the lock screen while the vault is still open for work that
/// goes on, see [VaultController.lockScreen].
final screenLockProvider =
    NotifierProvider<ScreenLock, bool>(ScreenLock.new);

class ScreenLock extends Notifier<bool> {
  @override
  bool build() => false;
  void set(bool locked) => state = locked;
}

/// Null while locked. Everything below depends on it, so locking also drops
/// decrypted data held by the other providers.
final repositoryProvider = Provider<ChatRepository?>((ref) {
  final status = ref.watch(vaultStatusProvider);
  if (status == VaultStatus.locked) return null;
  return ref.read(vaultProvider).repository;
});

// --------------------------------------------------------------- settings

final settingsProvider =
    AsyncNotifierProvider<SettingsController, AppSettings>(
        SettingsController.new);

class SettingsController extends AsyncNotifier<AppSettings> {
  @override
  Future<AppSettings> build() async =>
      await ref.watch(repositoryProvider)?.settings() ?? const AppSettings();

  Future<void> set(AppSettings s) async {
    state = AsyncData(s);
    await ref.read(repositoryProvider)?.saveSettings(s);
  }
}

// -------------------------------------------------------------- providers

final grokSignInProvider = Provider((_) => GrokSignIn());

final providersProvider =
    AsyncNotifierProvider<ProvidersController, List<ProviderConfig>>(
        ProvidersController.new);

class ProvidersController extends AsyncNotifier<List<ProviderConfig>> {
  @override
  Future<List<ProviderConfig>> build() async =>
      await ref.watch(repositoryProvider)?.providers() ?? const [];

  Future<void> save(ProviderConfig p) async {
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    // The account changes behind an open form, see [setAccount].
    final stored = await _stored(p.id);
    await repo.saveProvider(
        stored == null ? p : p.copyWith(account: () => stored.account));
    state = AsyncData(await repo.providers());
  }

  Future<ProviderConfig?> _stored(String id) async =>
      (await future).where((p) => p.id == id).firstOrNull;

  /// Signs a saved provider in, or out with null.
  Future<void> setAccount(String id, Account? account) async {
    final repo = ref.read(repositoryProvider);
    final stored = await _stored(id);
    if (repo == null || stored == null) return;
    await repo.saveProvider(stored.copyWith(account: () => account));
    state = AsyncData(await repo.providers());
  }

  final _refreshes = <String, Future<Account>>{};

  /// [p] ready for a request: with a Grok subscription the access token takes
  /// the place of the API key, renewed when it is about to expire.
  Future<ProviderConfig> ready(ProviderConfig p) async {
    if (!p.grokSubscription) return p;
    var account = (await _stored(p.id))?.account;
    if (account == null) {
      throw ProviderException(
          tr('Sign in to your xAI account in the provider settings'));
    }
    if (account.expiresAt.difference(DateTime.now()) <
        const Duration(minutes: 5)) {
      // A refresh token works once: chats that need it together share a call.
      account = await (_refreshes[p.id] ??= _refresh(p.id, account)
          .whenComplete(() {
        // Not returned: whenComplete would wait for the call to itself.
        _refreshes.remove(p.id);
      }));
    }
    return p.copyWith(baseUrl: grokBaseUrl, apiKey: account.accessToken);
  }

  Future<Account> _refresh(String id, Account old) async {
    Future<void> replace(Account? account) async {
      // Unless the user signed out or in again meanwhile.
      final current = (await _stored(id))?.account;
      if (current?.refreshToken == old.refreshToken) {
        await setAccount(id, account);
      }
    }

    try {
      final account = await ref.read(grokSignInProvider).refresh(old);
      await replace(account);
      return account;
    } on SignInExpiredException {
      await replace(null);
      rethrow;
    }
  }

  Future<void> delete(String id) async {
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    await repo.deleteProvider(id);
    state = AsyncData(await repo.providers());
  }

  /// Fetches the model list and merges it with the current selection: models
  /// that were enabled stay enabled. Does not save; the user picks first.
  Future<List<ModelInfo>> fetchModels(ProviderConfig p) async {
    final fetched =
        await ref.read(chatServiceProvider).fetchModels(await ready(p));
    final enabled = {for (final m in p.enabledModels) m.id};
    return [
      for (final m in fetched) m.copyWith(enabled: enabled.contains(m.id)),
    ];
  }

  Future<AttestationReport> verify(ProviderConfig p, String modelId) =>
      ref.read(chatServiceProvider).verify(p, modelId);
}

/// A selectable model together with its provider.
@immutable
class ModelChoice {
  const ModelChoice(this.provider, this.model);
  final ProviderConfig provider;
  final ModelInfo model;
  ModelRef get ref => ModelRef(provider.id, model.id);
}

/// Every enabled model of every provider, in provider order.
final modelChoicesProvider = Provider<List<ModelChoice>>((ref) => [
      for (final p in ref.watch(providersProvider).value ?? const [])
        for (final m in p.enabledModels) ModelChoice(p, m),
    ]);

// ---------------------------------------------------------- system prompts

final systemPromptsProvider =
    AsyncNotifierProvider<SystemPromptsController, List<SystemPrompt>>(
        SystemPromptsController.new);

class SystemPromptsController extends AsyncNotifier<List<SystemPrompt>> {
  @override
  Future<List<SystemPrompt>> build() async =>
      await ref.watch(repositoryProvider)?.systemPrompts() ?? const [];

  Future<void> save(SystemPrompt p) async {
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    await repo.saveSystemPrompt(p);
    state = AsyncData(await repo.systemPrompts());
  }

  Future<void> delete(String id) async {
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    await repo.deleteSystemPrompt(id);
    state = AsyncData(await repo.systemPrompts());
  }
}

// ----------------------------------------------------------- conversations

final conversationsProvider =
    AsyncNotifierProvider<ConversationsController, List<Conversation>>(
        ConversationsController.new);

class ConversationsController extends AsyncNotifier<List<Conversation>> {
  @override
  Future<List<Conversation>> build() async =>
      await ref.watch(repositoryProvider)?.conversations() ?? const [];

  Future<void> reload() async {
    final repo = ref.read(repositoryProvider);
    if (repo != null) state = AsyncData(await repo.conversations());
  }

  Future<List<Conversation>> search(String query) async =>
      await ref.read(repositoryProvider)?.searchConversations(query) ??
      const [];

  Future<void> rename(Conversation c, String title) =>
      _save(c.copyWith(title: title));
  Future<void> togglePin(Conversation c) =>
      _save(c.copyWith(pinned: !c.pinned));

  Future<void> _save(Conversation c) async {
    await ref.read(repositoryProvider)?.saveConversation(c);
    final chat = chatProvider(c.id);
    if (ref.read(chat.exists)) ref.read(chat.notifier).adopt(c);
    await reload();
  }

  Future<void> delete(String id) async {
    await ref.read(activeRepliesProvider).stop(id);
    await ref.read(repositoryProvider)?.deleteConversation(id);
    // An open screen of this chat must not save it back.
    ref
      ..invalidate(chatProvider(id))
      ..invalidate(browserProvider(id));
    await reload();
  }
}

// ------------------------------------------------------------------- chat

@immutable
class ChatState {
  const ChatState({
    required this.conversation,
    this.messages = const [],
    this.hasEarlier = false,
    this.isStreaming = false,
    this.isPersisted = false,
    this.attestation,
    this.isVerifying = false,
    this.isCompacting = false,
    this.protectionFailed = false,
    this.approval,
    this.toolOutput = const {},
  });

  final Conversation conversation;

  /// The loaded end of the chat, oldest first.
  final List<ChatMessage> messages;

  /// The chat has messages before [messages], see [ChatController.loadEarlier].
  final bool hasEarlier;

  /// True until the model has finished, its work with tools included.
  final bool isStreaming;

  /// False for a new chat that has no messages yet.
  final bool isPersisted;

  /// Latest attestation for the current model, if any was run.
  final AttestationReport? attestation;

  /// The last attempt to verify or encrypt failed, whatever [attestation] says.
  final bool protectionFailed;

  /// Waiting for attestation: nothing has been sent yet.
  final bool isVerifying;

  /// The older part is being compressed before the next request.
  final bool isCompacting;

  /// The tool call that waits for the user's permission.
  final ToolApproval? approval;

  /// Live output of running tools, by call id.
  final Map<String, String> toolOutput;

  /// Looked for from the end, where the messages that change are.
  ChatMessage? message(String id) {
    for (var i = messages.length - 1; i >= 0; i--) {
      if (messages[i].id == id) return messages[i];
    }
    return null;
  }

  /// Whether [id] is the last message, not counting a summary after it.
  bool isLast(String id) =>
      messages.reversed
          .where((m) => m.summaryOf == null)
          .firstOrNull
          ?.id ==
      id;

  ChatState copyWith({
    Conversation? conversation,
    List<ChatMessage>? messages,
    bool? hasEarlier,
    bool? isStreaming,
    bool? isPersisted,
    AttestationReport? Function()? attestation,
    bool? isVerifying,
    bool? isCompacting,
    bool? protectionFailed,
    ToolApproval? Function()? approval,
    Map<String, String>? toolOutput,
  }) =>
      ChatState(
        conversation: conversation ?? this.conversation,
        messages: messages ?? this.messages,
        hasEarlier: hasEarlier ?? this.hasEarlier,
        isStreaming: isStreaming ?? this.isStreaming,
        isPersisted: isPersisted ?? this.isPersisted,
        attestation: attestation != null ? attestation() : this.attestation,
        isVerifying: isVerifying ?? this.isVerifying,
        isCompacting: isCompacting ?? this.isCompacting,
        protectionFailed: protectionFailed ?? this.protectionFailed,
        approval: approval != null ? approval() : this.approval,
        toolOutput: toolOutput ?? this.toolOutput,
      );
}

/// One chat, by conversation id. An unknown id is a new, unsaved chat.
final chatProvider = AsyncNotifierProvider.autoDispose
    .family<ChatController, ChatState, String>(ChatController.new);

final contextUsageProvider =
    FutureProvider.autoDispose.family<ContextUsage?, String>((ref, id) {
  ref
    ..watch(chatProvider(id).select((s) => (
          s.value?.conversation,
          s.value?.messages.length,
          s.value?.isStreaming,
        )))
    ..watch(modelChoicesProvider)
    ..watch(agentSettingsProvider);
  return ref.read(chatProvider(id).notifier).contextUsage();
});

class ChatController extends AsyncNotifier<ChatState> {
  ChatController(this.conversationId);
  final String conversationId;

  StreamSubscription<ChatEvent>? _sub;
  _Run? _run;

  /// Ends the current request to the model.
  Completer<MessageStatus>? _reply;

  /// The message being written; others may follow it.
  String? _replyId;
  ProviderException? _replyError;
  final _approvals = <_PendingApproval>[];
  late AgentTeam _team;

  /// The subagents of this chat.
  AgentTeam get team => _team;
  void Function()? _releaseKeepAlive;
  DateTime _lastFlush = DateTime(0);

  ChatRepository? get _repo => ref.read(repositoryProvider);
  ChatState? get _s => ref.mounted ? state.value : null;

  @override
  Future<ChatState> build() async {
    final repo = ref.watch(repositoryProvider);
    final now = DateTime.now();
    final active = ref.read(activeRepliesProvider);
    final team = _team = AgentTeam(_Host(this, ref));
    ref.onDispose(team.dispose);
    ref.onDispose(() {
      _sub?.cancel();
      _sub = null;
      _run?.cancel();
      _endReply(MessageStatus.stopped);
      active.unregister(conversationId);
    });
    if (repo != null) {
      for (final c in await repo.conversations()) {
        if (c.id != conversationId) continue;
        final (messages, more) = await _page(repo);
        return ChatState(
          conversation: c,
          isPersisted: true,
          messages: messages,
          hasEarlier: more,
        );
      }
    }
    final settings = await repo?.settings();
    final agent = await repo?.agentSettings();
    final prompts = await repo?.systemPrompts() ?? const <SystemPrompt>[];
    return ChatState(
      conversation: Conversation(
        id: conversationId,
        title: '',
        createdAt: now,
        updatedAt: now,
        model: settings?.lastModel,
        tools: agent?.lastTools ?? const {},
        systemPrompt:
            prompts.where((p) => p.isDefault).firstOrNull?.content ?? '',
      ),
    );
  }

  static const _pageSize = 60;

  /// The messages before [before], or the last ones, and whether there are
  /// more. A page never begins between a tool call and its results.
  Future<(List<ChatMessage>, bool)> _page(ChatRepository repo,
      {String? before, int size = _pageSize}) async {
    var page = <ChatMessage>[];
    while (true) {
      final part = await repo.messages(conversationId,
          limit: size, before: page.firstOrNull?.id ?? before);
      page = [
        for (final m in part)
          // The app was killed in the middle of a reply.
          m.status == MessageStatus.streaming
              ? m.copyWith(status: MessageStatus.stopped)
              : m,
        ...page,
      ];
      final more = part.length == size;
      if (!more) return (page, false);
      final step = page.indexWhere((m) => m.role == MessageRole.assistant);
      if (step >= 0) {
        // The results at the start come with their call, in the next page.
        return (beginsInsideStep(page) ? page.sublist(step) : page, true);
      }
    }
  }

  Future<void>? _loading;

  /// Adds the page before the loaded messages.
  Future<void> loadEarlier() =>
      _loading ??= _loadEarlier().whenComplete(() {
        _loading = null;
      });

  Future<void> _loadEarlier() async {
    final repo = _repo;
    final s = _s;
    if (repo == null || s == null || !s.hasEarlier) return;
    final first = s.messages.firstOrNull?.id;
    final (page, more) = await _page(repo, before: first);
    final now = _s;
    // Something may have been deleted meanwhile: then the next time.
    if (now == null || now.messages.firstOrNull?.id != first) return;
    state = AsyncData(now
        .copyWith(messages: [...page, ...now.messages], hasEarlier: more));
  }

  /// The chat as far back as the model needs it: to what the last summary
  /// covers, or all of it. What is not on the screen is kept only while the
  /// model works.
  Future<List<ChatMessage>> _whole(_Run run) async {
    final repo = _repo;
    bool enough(List<ChatMessage> messages) {
      final end = messages.lastWhere((m) => m.summaryOf != null,
          orElse: () => messages.first).summaryOf;
      return end != null && messages.any((m) => m.id == end);
    }

    if (run.earlier == null &&
        (_s?.hasEarlier ?? false) &&
        repo != null &&
        !enough(_s!.messages)) {
      var earlier = <ChatMessage>[];
      var more = true;
      while (more &&
          ref.mounted &&
          !enough([...earlier, ..._s!.messages])) {
        final List<ChatMessage> page;
        (page, more) = await _page(repo,
            before: earlier.firstOrNull?.id ?? _s?.messages.firstOrNull?.id,
            size: 200);
        earlier = [...page, ...earlier];
        // The database works on this thread: let frames through.
        await Future<void>.delayed(Duration.zero);
      }
      run.earlier = earlier;
    }
    final loaded = _s?.messages ?? const <ChatMessage>[];
    // The user may have scrolled up since.
    final ids = {for (final m in loaded) m.id};
    final whole = [
      for (final m in run.earlier ?? const <ChatMessage>[])
        if (!ids.contains(m.id)) m,
      ...loaded,
    ];
    return run.choice.provider.returnsReasoning ? withReasoning(whole) : whole;
  }

  /// The model that will be used: the chat's own if it is still enabled,
  /// otherwise the first available one.
  ModelChoice? currentModel() {
    final choices = ref.read(modelChoicesProvider);
    final want = _s?.conversation.model;
    return choices.where((c) => c.ref == want).firstOrNull ??
        choices.firstOrNull;
  }

  /// Takes over a title/pin change made in the chat list.
  void adopt(Conversation c) {
    final s = _s;
    if (s != null) state = AsyncData(s.copyWith(conversation: c));
  }

  Future<void> setModel(ModelRef model) async {
    await _updateConversation((c) => c.copyWith(model: model),
        resetAttestation: true);
    final settings = await ref.read(settingsProvider.future);
    await ref
        .read(settingsProvider.notifier)
        .set(settings.copyWith(lastModel: model));
  }

  Future<void> setSystemPrompt(String text) =>
      _updateConversation((c) => c.copyWith(systemPrompt: text));

  /// The user's reaction to a message; null takes it back.
  Future<void> setReaction(String id, String? emoji) async {
    final s = _s;
    final i = s?.messages.indexWhere((m) => m.id == id) ?? -1;
    if (s == null || i < 0) return;
    final m = s.messages[i].copyWith(reaction: () => emoji);
    _setMessages([...s.messages]..[i] = m);
    await _repo?.saveMessage(m);
  }

  Future<bool> _react(String emoji) async {
    bool byUser(ChatMessage m) => m.role == MessageRole.user && !m.isEvent;
    while (_s != null && !_s!.messages.any(byUser) && _s!.hasEarlier) {
      await loadEarlier();
    }
    final m = _s?.messages.where(byUser).lastOrNull;
    if (m == null) return false;
    await setReaction(m.id, emoji);
    return true;
  }

  Future<void> setTools(Set<ToolGroup> tools) async {
    await _updateConversation((c) => c.copyWith(tools: tools));
    await ref
        .read(agentSettingsProvider.notifier)
        .change((s) => s.copyWith(lastTools: tools));
  }

  Future<void> setParameters(
          {double? temperature,
          int? maxTokens,
          ThinkingMode thinking = ThinkingMode.auto,
          int? compactAt,
          int? imageLimit}) =>
      _updateConversation((c) => c.copyWith(
          temperature: () => temperature,
          maxTokens: () => maxTokens,
          thinking: thinking,
          compactAt: () => compactAt,
          imageLimit: () => imageLimit));

  Future<void> rename(String title) =>
      _updateConversation((c) => c.copyWith(title: title));

  Future<void> _updateConversation(Conversation Function(Conversation) f,
      {bool resetAttestation = false}) async {
    final s = _s;
    if (s == null) return;
    final c = f(s.conversation);
    state = AsyncData(s.copyWith(
        conversation: c,
        attestation: resetAttestation ? () => null : null,
        protectionFailed: resetAttestation ? false : null));
    if (s.isPersisted) {
      await _repo?.saveConversation(c);
      await ref.read(conversationsProvider.notifier).reload();
    }
  }

  /// Sends a user message and streams the answer. Throws [ProviderException]
  /// when no model is available; delivery errors land in the message itself.
  ///
  /// [files] must have been placed with [placeFile].
  Future<void> send(String text,
      {List<ChatImage> images = const [],
      List<DraftFile> files = const []}) async {
    final s = _s;
    text = text.trim();
    if (s == null || (text.isEmpty && images.isEmpty && files.isEmpty)) {
      return;
    }
    final choice = _requireModel();
    final msg = ChatMessage(
      id: newId(),
      conversationId: conversationId,
      role: MessageRole.user,
      content: text,
      createdAt: DateTime.now(),
      privacy: choice.provider.privacy,
      images: images,
      files: [for (final f in files) _describe(f)],
    );
    await _persistConversation(
        titleFrom: text.isNotEmpty
            ? text
            : images.isNotEmpty
                ? tr('Photo')
                : files.first.name);
    // Keeps the order in the database: the reply was there first.
    final writing =
        _s?.messages.where((m) => m.status == MessageStatus.streaming);
    for (final m in [...?writing]) {
      await _repo?.saveMessage(m);
    }
    await _repo
        ?.saveMessage(msg, fileData: [for (final f in files) f.stored!]);
    _setMessages([..._s?.messages ?? const [], msg]);
    if (_run case final run?) return _steer(run);
    await _generate(choice);
  }

  void _steer(_Run run) {
    run.steer();
    _team.wake();
    final reply = _reply;
    if (reply == null || reply.isCompleted) return;
    if (_s?.message(_replyId ?? '')?.toolCalls.isNotEmpty ?? true) return;
    run.cut = true;
    final sub = _sub;
    _sub = null;
    unawaited(sub?.cancel());
    _endReply(MessageStatus.stopped);
  }

  static ChatFile _describe(DraftFile f) {
    final stored = f.stored!;
    final size = pictureSize(stored);
    return ChatFile(
        name: f.name,
        size: stored.size,
        width: size?.$1,
        height: size?.$2);
  }

  /// Whether files can be put into this chat's folder now. Throws
  /// [SandboxException] when the environment has to be set up first and
  /// [ProviderException] when the model could not reach them.
  Future<void> checkFiles() async {
    if (currentModel()?.provider.privacy == PrivacyMode.veniceE2ee) {
      throw ProviderException(
          tr('Venice E2EE cannot work with files. Choose another model.'));
    }
    await checkSandbox(ref.read(sandboxProvider));
  }

  /// Puts [files] into the folder of this chat, where the model works, and
  /// keeps an encrypted copy. [onPlaced] gets each with the name it got there.
  /// Turns the environment on for the chat. Leaves out what [isDropped] names.
  /// The storage stays open until [afterwards] has ended.
  Future<void> placeFiles(List<DraftFile> files,
      {required void Function(int index, DraftFile placed) onPlaced,
      void Function(DraftFile file, int bytes)? onProgress,
      bool Function(DraftFile file)? isDropped,
      Future<void> Function()? afterwards}) async {
    final active = ref.read(activeRepliesProvider);
    final background = ref.read(backgroundWorkProvider);
    final keepAlive = ref.keepAlive();
    final work = newId();
    final stop = Completer<void>();
    final release = active.registerUpload(conversationId, () {
      if (!stop.isCompleted) stop.complete();
    });
    background.begin(work);
    try {
      for (final (i, file) in files.indexed) {
        if (file.stored != null || (isDropped?.call(file) ?? false)) continue;
        final placed = await _placeFile(file, stop,
            onProgress: (bytes) => onProgress?.call(file, bytes),
            isDropped: () => isDropped?.call(file) ?? false);
        if (placed != null) onPlaced(i, placed);
      }
      final tools = _s?.conversation.tools ?? const {};
      if (!tools.contains(ToolGroup.sandbox)) {
        await _updateConversation(
            (c) => c.copyWith(tools: {...tools, ToolGroup.sandbox}));
      }
      await afterwards?.call();
    } on SandboxException catch (e) {
      throw ProviderException(e.message);
    } on StorageException catch (e) {
      throw ProviderException(e.message);
    } finally {
      release();
      background.end(work);
      keepAlive.close();
    }
  }

  Future<DraftFile?> _placeFile(DraftFile file, Completer<void> stop,
      {required void Function(int bytes) onProgress,
      required bool Function() isDropped}) async {
    final repo = _repo;
    if (repo == null) throw ProviderException(tr('The storage is locked.'));
    final upload = SandboxUpload(ref.read(sandboxProvider),
        chatFolder(conversationId), file.name, newId(),
        cancelled: stop.future);
    void check() {
      if (stop.isCompleted) {
        throw ProviderException(tr('The work was stopped.'));
      }
      if (isDropped()) throw const _Dropped();
    }

    Stream<Uint8List> pass() async* {
      var sent = 0;
      await for (final part in file.open()) {
        check();
        sent += part.length;
        if (sent > maxFileSize) throw fileTooLarge(file.name);
        await upload.add(part);
        onProgress(sent);
        yield part;
      }
    }

    StoredFile? stored;
    var done = false;
    try {
      stored = await repo.storeFile(pass());
      check();
      final name = await upload.finish();
      done = true;
      return DraftFile(name, file.open, size: stored.size, stored: stored);
    } on _Dropped {
      return null;
    } on SandboxException {
      check();
      rethrow;
    } finally {
      if (!done) {
        await upload.abort();
        if (stored != null) await repo.discardFile(stored);
      }
    }
  }

  ModelChoice _requireModel() =>
      currentModel() ??
      (throw ProviderException(
          tr('No models are enabled. Add a provider in the settings.')));

  /// Drops the last answer (or everything after [messageId]) and asks again.
  Future<void> regenerate([String? messageId]) async {
    if (_s == null || _s!.isStreaming || _s!.messages.isEmpty) return;
    final choice = _requireModel();
    ChatState s;
    int i;
    while (true) {
      s = _s!;
      i = messageId == null
          ? s.messages.length - 1
          : s.messages.indexWhere((m) => m.id == messageId);
      if (i < 0) return;
      // Keep the user message, remove the answer.
      while (i >= 0 &&
          (s.messages[i].role != MessageRole.user || s.messages[i].isEvent)) {
        i--;
      }
      if (i >= 0) break;
      if (!s.hasEarlier) return;
      // The question to a long piece of work is further up.
      await loadEarlier();
      if (_s == null || _s!.isStreaming) return;
    }
    await _repo?.deleteMessagesFrom(conversationId, s.messages[i].id,
        inclusive: false);
    final summary = s.messages
        .skip(i + 1)
        .where((m) => m.summaryOf != null)
        .where((m) {
      final end = s.messages.indexWhere((x) => x.id == m.summaryOf);
      return end < 0 ? s.hasEarlier : end < i;
    }).lastOrNull;
    if (summary != null) await _repo?.saveMessage(summary);
    _setMessages([...s.messages.take(i + 1), ?summary]);
    await _generate(choice);
  }

  /// Whether [m] broke off and can go on from there: it has text, or it is a
  /// step of longer work whose earlier steps would be lost by asking again.
  bool canResume(ChatMessage m) {
    final messages = [
      for (final x in _s?.messages ?? const <ChatMessage>[])
        if (x.summaryOf == null) x,
    ];
    if (messages.lastOrNull?.id != m.id || m.role != MessageRole.assistant) {
      return false;
    }
    // A complete reply with an error was cut at the token limit.
    if (m.status == MessageStatus.streaming ||
        m.status == MessageStatus.complete && m.error == null) {
      return false;
    }
    return m.content.isNotEmpty ||
        messages.length > 1 &&
            messages[messages.length - 2].role == MessageRole.tool;
  }

  /// Goes on with a reply that broke off, keeping what has arrived.
  Future<void> resume(String id) async {
    final s = _s;
    final m = s?.messages.where((m) => m.id == id).firstOrNull;
    if (s == null || s.isStreaming || m == null || !canResume(m)) return;
    final choice = _requireModel();
    await _dropSummaries(id);
    if (m.content.isEmpty) {
      await _forget(m);
      await _generate(choice);
    } else {
      await _generate(choice, resumed: m);
    }
  }

  /// Rewrites a message. With [resend] (user messages only) everything after
  /// it is removed and a new answer is requested.
  Future<void> editMessage(String id, String content,
      {bool resend = false}) async {
    final s = _s;
    if (s == null || s.isStreaming) return;
    final i = s.messages.indexWhere((m) => m.id == id);
    if (i < 0) return;
    if (content.trim().isEmpty &&
        s.messages[i].images.isEmpty &&
        s.messages[i].files.isEmpty) {
      return;
    }
    final m = s.messages[i].copyWith(content: content.trim(), edited: true);
    await _repo?.saveMessage(m);
    _setMessages([...s.messages]..[i] = m);
    await _dropSummaries(id);
    await ref.read(conversationsProvider.notifier).reload();
    if (resend && m.role == MessageRole.user) await regenerate(id);
  }

  /// What was changed or deleted must not live on in a summary.
  Future<void> _dropSummaries(String id) async {
    final messages = _s?.messages ?? const <ChatMessage>[];
    final at = messages.indexWhere((m) => m.id == id);
    final gone = {
      for (final m in messages.skip(at + 1))
        if (m.summaryOf case final end?
            when messages.indexWhere((x) => x.id == end) >= at)
          m.id,
    };
    if (at < 0 || gone.isEmpty) return;
    for (final id in gone) {
      await _repo?.deleteMessage(id);
    }
    _setMessages([
      for (final m in _s?.messages ?? const <ChatMessage>[])
        if (!gone.contains(m.id)) m,
    ]);
  }

  /// Deletes a message, and with it the results of its tool calls.
  Future<void> deleteMessage(String id) async {
    // What a running answer is made of must not disappear under it.
    final target = _s?.messages.where((m) => m.id == id).firstOrNull;
    if (target == null) return;
    if (target.role != MessageRole.user) await stop();
    await _dropSummaries(id);
    final calls = {for (final c in target.toolCalls) c.id};
    final gone = {
      for (final m in _s?.messages ?? const <ChatMessage>[])
        if (m.id == id || calls.contains(m.toolResult?.callId)) m.id,
    };
    for (final id in gone) {
      await _repo?.deleteMessage(id);
    }
    _run?.earlier?.removeWhere((m) => gone.contains(m.id));
    _setMessages([
      for (final m in _s?.messages ?? const <ChatMessage>[])
        if (!gone.contains(m.id)) m,
    ]);
    await ref.read(conversationsProvider.notifier).reload();
  }

  /// Stops the model and keeps what has arrived.
  Future<void> stop() async {
    final run = _run;
    if (run == null) return;
    run.cancel();
    final sub = _sub;
    _sub = null;
    unawaited(sub?.cancel());
    _endReply(MessageStatus.stopped);
    await run.done.future;
  }

  void answerApproval(ApprovalAnswer answer) {
    final first = _approvals.firstOrNull;
    if (first == null || _s?.approval != first.approval) return;
    final rule = first.approval.rule;
    if (answer != ApprovalAnswer.chat) {
      return first.answer.complete(answer == ApprovalAnswer.once);
    }
    (ref.read(chatAllowancesProvider)[conversationId] ??= {}).add(rule);
    for (final p in _approvals) {
      if (p.approval.rule == rule) p.answer.complete(true);
    }
  }

  /// Runs attestation for the current model without sending anything.
  Future<AttestationReport> verifyNow() async {
    final choice = _requireModel();
    final s = _s;
    if (s != null) state = AsyncData(s.copyWith(isVerifying: true));
    AttestationReport? report;
    var failed = true;
    try {
      report = await ref
          .read(chatServiceProvider)
          .verify(choice.provider, choice.model.id);
      failed = !report.ok;
      return report;
    } on ConfidentialException catch (e) {
      report = e.report;
      rethrow;
    } finally {
      final s = _s;
      if (s != null) {
        state = AsyncData(
            s.copyWith(
                isVerifying: false,
                attestation: () => report,
                protectionFailed: failed));
      }
    }
  }

  Future<void> _persistConversation({required String titleFrom}) async {
    final s = _s;
    if (s == null) return;
    var c = s.conversation.copyWith(updatedAt: DateTime.now());
    if (c.title.isEmpty) {
      final line = titleFrom.split('\n').first.trim();
      final chars = line.runes.toList();
      c = c.copyWith(
          title: chars.length > 48
              ? '${String.fromCharCodes(chars.take(48))}…'
              : line);
    }
    await _repo?.saveConversation(c);
    state = AsyncData(s.copyWith(conversation: c, isPersisted: true));
  }

  /// Asks the model and lets it use tools until it has an answer.
  Future<void> _generate(ModelChoice choice, {ChatMessage? resumed}) async {
    final s = _s;
    if (s == null || _run != null) return;
    final run = _Run(choice, s.conversation)..resumed = resumed;
    await _occupy(run, () async {
      await _prepareTools(run);
      await _work(run);
    });
  }

  Future<void> compactNow({int keep = 0}) async {
    final s = _s;
    if (s == null || _run != null) return;
    final choice = _requireModel();
    final run = _Run(choice, s.conversation);
    try {
      await _occupy(run, () => _compactNow(run, keep));
    } finally {
      if (_s != null &&
          !run.cancelled &&
          _wasSpokenTo(run)) {
        await _generate(choice);
      }
    }
  }

  Future<void> _compactNow(_Run run, int keep) async {
    final history =
        contextOf(await _whole(run), run.conversation.imageLimit);
    if (!ref.mounted || run.cancelled) return;
    final cut = cutKeeping(history, keep);
    if (cut == null) {
      throw ProviderException(tr('There is nothing to compress yet.'));
    }
    final part = history.sublist(0, cut);
    final loaded = {for (final m in _s!.messages) m.id};
    final covered = {
      for (final m in part)
        if (loaded.contains(m.id)) m.id,
    };
    state = AsyncData(_s!.copyWith(isCompacting: true));
    try {
      final chosen = run.conversation.compactAt;
      final summary = await Compactor.summarize(part,
          conversationId: conversationId,
          id: newId(),
          budget: compactLimit(
              chosen: chosen == 0 ? null : chosen,
              contextLength: run.choice.model.contextLength)!,
          ask: (system, text) => _askPlainly(run, system, text));
      if (summary == null || !ref.mounted || run.cancelled) return;
      final left = {for (final m in _s!.messages) m.id};
      if (left.containsAll(covered)) await _addMessage(summary);
    } catch (e) {
      throw _asProviderError(e);
    } finally {
      final s = _s;
      if (s != null) state = AsyncData(s.copyWith(isCompacting: false));
    }
  }

  Future<ContextUsage?> contextUsage() async {
    final s = _s;
    final choice = currentModel();
    if (s == null || choice == null) return null;
    final run = _Run(choice, s.conversation);
    await _prepareTools(run);
    if (!ref.mounted) return null;
    final whole = await _whole(run);
    if (!ref.mounted) return null;
    return measureContext(whole,
        systemPrompt: run.systemPrompt,
        tools: [for (final t in run.tools) t.spec],
        imageLimit: s.conversation.imageLimit,
        limit: compactLimit(
            chosen: s.conversation.compactAt,
            contextLength: choice.model.contextLength),
        window: choice.model.contextLength);
  }

  Future<void> _occupy(_Run run, Future<void> Function() work) async {
    final s = _s;
    if (s == null || _run != null) return;
    _run = run;
    _releaseKeepAlive ??= ref.keepAlive().close;
    ref.read(activeRepliesProvider).register(conversationId, stop);
    state = AsyncData(s.copyWith(isStreaming: true, toolOutput: const {}));
    final background = ref.read(backgroundWorkProvider);
    background.begin(conversationId);
    try {
      await work();
    } finally {
      _team
        ..stopAll()
        ..takeNews();
      _run = null;
      final s = _s;
      if (s != null) {
        state = AsyncData(s.copyWith(
            isStreaming: false,
            isVerifying: false,
            toolOutput: const {},
            // Only needed inside one run, see [ChatMessage.replay].
            messages: [
              for (final m in s.messages)
                m.replay == null ? m : m.copyWith(replay: () => null),
            ]));
        ref.read(activeRepliesProvider).unregister(conversationId);
        if (run.usedBrowser) {
          ref.read(browserProvider(conversationId)).runEnded();
        }
      }
      _releaseKeepAlive?.call();
      _releaseKeepAlive = null;
      background.end(conversationId);
      run.done.complete();
    }
  }

  Future<void> _work(_Run run) async {
    var failures = 0;
    for (var step = 1; !run.cancelled; step++) {
      await _deliverNews(run);
      if (_wasSpokenTo(run)) await _renew(run);
      if (!ref.mounted || run.cancelled) return;
      run.listen(_s?.messages ?? const []);
      final agents = run.hasAgents;
      final maxSteps = agents ? _maxTeamSteps : _maxSteps;
      final whole = await _compacted(run);
      if (whole == null) return;
      if (_wasSpokenTo(run)) continue;
      final reply = await _ask(run, whole);
      if (reply == null) return;
      if (run.cut && !run.cancelled) {
        run.cut = false;
        failures = 0;
        if (reply.content.isEmpty) await _forget(reply);
        continue;
      }
      if (reply.status != MessageStatus.complete) {
        final error = _replyError;
        if (reply.status == MessageStatus.error &&
            error != null &&
            isOverflow(error) &&
            _s?.conversation.compactAt != 0 &&
            run.compactor.overflowed(run.used)) {
          if (reply.content.isEmpty) await _forget(reply);
          continue;
        }
        // Long work must survive a tunnel or a lift.
        if (!agents ||
            reply.status != MessageStatus.error ||
            error == null ||
            !canRetry(error) ||
            failures >= retryDelays.length) {
          return;
        }
        final pause = Future<void>.delayed(retryDelays[failures++]);
        await Future.any([pause, run.cancelSignal, run.steered]);
        if (run.cancelled) return;
        if (reply.content.isEmpty) {
          await _forget(reply);
        } else if (canResume(reply)) {
          run.resumed = reply;
        }
        continue;
      }
      failures = 0;
      if (reply.toolCalls.isNotEmpty) {
        await _runTools(run, reply);
        if (step < maxSteps || run.cancelled) continue;
        return _addMessage(_newReply(run).copyWith(
            status: MessageStatus.error,
            error: () => tr('Paused after {0} steps. Write “continue” if '
                'the work is still needed.', [maxSteps])));
      }
      // It may have nothing to add to what it said or did.
      if (agents && reply.isEmpty) await _forget(reply);
      // The user's next words and reports of subagents go on with the work.
      while (!run.cancelled && !_team.hasNews && !_wasSpokenTo(run)) {
        if (_team.working.isEmpty) return;
        await Future.any([_team.woken, run.cancelSignal]);
        if (!_team.hasNews) _team.takeNews();
      }
    }
  }

  Future<void> _renew(_Run run) async {
    final conversation = _s?.conversation;
    final choice = currentModel();
    if (conversation == null || choice == null) return;
    final moved = choice.ref != run.choice.ref;
    run
      ..conversation = conversation
      ..choice = choice
      ..systemPrompt = conversation.systemPrompt
      ..tools = const []
      ..resumed = null;
    await _prepareTools(run);
    if (!moved || !ref.mounted) return;
    _setMessages([
      for (final m in _s?.messages ?? const <ChatMessage>[])
        m.replay == null ? m : m.copyWith(replay: () => null),
    ]);
  }

  /// Whether the user wrote after the last request was made.
  bool _wasSpokenTo(_Run run) {
    final last = _s?.messages
        .where((m) => m.role == MessageRole.user && !m.isEvent)
        .lastOrNull;
    return last != null &&
        last.createdAt.isAfter(run.started) &&
        !run.heard.contains(last.id);
  }

  Future<void> _forget(ChatMessage m) async {
    await _repo?.deleteMessage(m.id);
    _setMessages([
      for (final x in _s?.messages ?? const <ChatMessage>[])
        if (x.id != m.id) x,
    ]);
  }

  /// Puts the reports of finished subagents into the chat.
  Future<void> _deliverNews(_Run run) async {
    for (final a in _team.takeNews()) {
      if (!ref.mounted) return;
      await _addMessage(ChatMessage(
        id: newId(),
        conversationId: conversationId,
        role: MessageRole.user,
        content: '«${a.name}» (${a.id}): ${a.phase.label.toLowerCase()}\n\n'
            '${shorten(a.report, _maxToolText)}',
        createdAt: DateTime.now(),
        isEvent: true,
      ));
    }
  }

  /// What the model reads: events and reactions are marked as such.
  static List<ChatMessage> _forModel(List<ChatMessage> messages) {
    final reactions = <String>[];
    return [
      for (final m in messages)
        if (m.role == MessageRole.assistant || m.toolResult != null)
          () {
            if (m.role == MessageRole.assistant && m.reaction != null) {
              final text = m.content.replaceAll(RegExp(r'\s+'), ' ').trim();
              final start = String.fromCharCodes(text.runes.take(80));
              reactions.add('<reaction>${m.reaction} on your message '
                  '"$start"</reaction>\n');
            }
            return m;
          }()
        else
          () {
            final before = reactions.join();
            reactions.clear();
            return m.copyWith(
                content: before +
                    (m.isEvent && m.summaryOf == null
                        ? '<event>\n${m.content}\n</event>'
                        : m.content));
          }(),
    ];
  }

  /// Tells the model where the files of the user are.
  static ChatMessage _withFiles(ChatMessage m) {
    if (m.role != MessageRole.user || m.files.isEmpty) return m;
    final folder = chatFolder(m.conversationId);
    final note = [
      '<files>',
      'The user attached files. They are in your Ubuntu:',
      for (final f in m.files) '$folder/${f.name} (${f.size} bytes)',
      '</files>',
    ].join('\n');
    return m.copyWith(
        content: m.content.isEmpty ? note : '${m.content}\n\n$note');
  }

  static const _resumeRequest = 'Your last message was cut off. Continue it '
      'from exactly where it stops, even in the middle of a word or a code '
      'block. Write only the rest: no introduction, no repetition, no comment '
      'about the interruption.';
  static const _maxSteps = 100;
  static const _maxTeamSteps = 400;
  static const _maxToolText = 30000;

  Future<void> _prepareTools(_Run run) async {
    final groups = run.conversation.tools;
    final tools = [
      for (final t in ref.read(agentToolsProvider(conversationId)))
        if (groups.contains(t.group)) t,
    ];
    if (tools.isEmpty && !run.hasAgents) {
      run.systemPrompt = [
        formatPrompt,
        if (run.systemPrompt.isNotEmpty) run.systemPrompt,
      ].join('\n\n');
      return;
    }
    run.usedBrowser |= tools.any((t) => t.group == ToolGroup.browser);
    final settings = await ref.read(agentSettingsProvider.future);
    if (!ref.mounted) return;
    final available = {for (final t in tools) t.group};
    if (run.hasAgents) {
      run
        ..tools = [
          ...tools,
          ...teamTools(TeamDesk(
            team: _team,
            react: _react,
            tools: tools,
            model: run.choice.model.id,
            models: [
              for (final m in run.choice.provider.enabledModels) m.id,
            ],
            instructions: settings.instructions,
            compactAt: () => compactLimit(
                chosen: _s?.conversation.compactAt,
                contextLength: run.choice.model.contextLength),
            used: () => run.used,
            setCompactAt: (tokens) =>
                _updateConversation((c) => c.copyWith(compactAt: () => tokens)),
            compactNow: run.compactor.request,
            hub: available.contains(ToolGroup.sandbox)
                ? ref.read(mcpHubProvider)
                : null,
          )),
        ]
        ..systemPrompt = leadPrompt(
          groups: available,
          folder: chatFolder(conversationId),
          systemPrompt: run.conversation.systemPrompt,
          instructions: settings.instructions,
          now: DateTime.now(),
        );
      return;
    }
    run
      ..tools = tools
      ..systemPrompt = [
        formatPrompt,
        if (run.systemPrompt.isNotEmpty) run.systemPrompt,
        agentPrompt(available,
            folder: chatFolder(conversationId),
            instructions: settings.instructions),
      ].join('\n\n');
  }

  ChatMessage _newReply(_Run run) => ChatMessage(
        id: newId(),
        conversationId: conversationId,
        role: MessageRole.assistant,
        content: '',
        createdAt: DateTime.now(),
        status: MessageStatus.streaming,
        modelId: run.choice.model.id,
        privacy: run.choice.provider.privacy,
      );

  Future<void> _addMessage(ChatMessage m,
      {List<StoredFile> fileData = const []}) async {
    // Files are read back from the database as soon as they are shown.
    if (fileData.isNotEmpty) await _repo?.saveMessage(m, fileData: fileData);
    if (!ref.mounted) return;
    _setMessages([..._s?.messages ?? const [], m]);
    if (fileData.isEmpty) await _repo?.saveMessage(m);
  }

  /// [_whole] after compressing it if it has become too long; null when the
  /// chat is gone or the user stopped the work.
  Future<List<ChatMessage>?> _compacted(_Run run) async {
    final whole = await _whole(run);
    if (!ref.mounted) return null;
    final overhead =
        overheadTokens(run.systemPrompt, [for (final t in run.tools) t.spec]);
    void show(bool on) {
      final s = _s;
      if (s != null) state = AsyncData(s.copyWith(isCompacting: on));
    }

    ChatMessage? summary;
    try {
      summary = await run.compactor.run(
        whole,
        conversationId: conversationId,
        id: newId(),
        overhead: overhead,
        imageLimit: run.conversation.imageLimit,
        limit: compactLimit(
            // Not from the start of the run: the model may change it.
            chosen: _s?.conversation.compactAt,
            contextLength: run.choice.model.contextLength),
        onStart: () => show(true),
        ask: (system, text) => _askPlainly(run, system, text),
      );
    } finally {
      if (_s?.isCompacting ?? false) show(false);
    }
    if (!ref.mounted || run.cancelled) return null;
    if (summary != null) {
      await _addMessage(summary);
      if (!ref.mounted) return null;
      // Signed for the conversation as it was.
      _setMessages([
        for (final m in _s!.messages)
          m.replay == null ? m : m.copyWith(replay: () => null),
      ]);
    }
    final out = summary == null ? whole : await _whole(run);
    run.used = overhead +
        contextOf(out, run.conversation.imageLimit)
            .fold(0, (sum, m) => sum + messageTokens(m));
    return ref.mounted ? out : null;
  }

  /// One question outside the chat, to the model of the chat.
  Future<String?> _askPlainly(_Run run, String system, String text) async {
    final provider =
        await ref.read(providersProvider.notifier).ready(run.choice.provider);
    if (!ref.mounted) return null;
    return collectText(
        ref.read(chatServiceProvider).send(
            provider,
            ChatRequest(
              modelId: run.choice.model.id,
              systemPrompt: system,
              messages: [
                ChatMessage(
                    id: 'summary',
                    conversationId: conversationId,
                    role: MessageRole.user,
                    content: text,
                    createdAt: DateTime.now()),
              ],
            )),
        run.cancelSignal);
  }

  /// One request to the model. Returns its finished message, or null when the
  /// chat is gone.
  Future<ChatMessage?> _ask(_Run run, List<ChatMessage> whole) async {
    if (_s == null) return null;
    final choice = run.choice;
    var history = pairToolMessages([
      for (final m in contextOf(whole, run.conversation.imageLimit))
        if (!m.isEmpty) _withFiles(m),
    ]);
    history = _forModel(history);
    _replyError = null;
    final resumed = run.resumed;
    run.resumed = null;
    if (resumed != null) {
      // Not every model can go on from its own unfinished message, so all are
      // asked in words. The request is not kept.
      history = [
        ...history,
        ChatMessage(
          id: '${resumed.id}/resume',
          conversationId: conversationId,
          role: MessageRole.user,
          content: _resumeRequest,
          createdAt: DateTime.now(),
        ),
      ];
    }
    final done = _reply = Completer<MessageStatus>();
    String? error;
    // A check that is still good is not announced again with every message.
    final checked = _s!.attestation;
    final reuse = (ref.read(settingsProvider).value ?? const AppSettings())
        .verify
        .reuse;
    final stillGood = checked != null &&
        checked.ok &&
        !_s!.protectionFailed &&
        checked.modelId == choice.model.id &&
        checked.mode == choice.provider.privacy &&
        DateTime.now().difference(checked.verifiedAt) < reuse;
    state = AsyncData(_s!.copyWith(
        isVerifying: choice.provider.privacy.isConfidential && !stillGood));
    final blank = resumed?.copyWith(
            status: MessageStatus.streaming, error: () => null) ??
        _newReply(run);
    _replyId = blank.id;
    if (resumed == null) {
      await _addMessage(blank);
    } else {
      _setMessages([
        for (final m in _s!.messages) m.id == blank.id ? blank : m,
      ]);
    }
    if (ref.mounted) await ref.read(conversationsProvider.notifier).reload();
    var provider = choice.provider;
    try {
      if (ref.mounted) {
        provider = await ref.read(providersProvider.notifier).ready(provider);
      }
    } catch (e) {
      if (!done.isCompleted) {
        _replyError = _asProviderError(e);
        error = e is ProviderException
            ? e.message
            : tr('Could not get a reply. Check the connection.');
        _endReply(MessageStatus.error);
      }
    }
    if (ref.mounted && !done.isCompleted) {
      _sub = ref
          .read(chatServiceProvider)
          .send(
            provider,
            ChatRequest(
              modelId: choice.model.id,
              messages: history,
              systemPrompt: run.systemPrompt,
              temperature: run.conversation.temperature,
              maxTokens: run.conversation.maxTokens,
              thinking: run.conversation.thinking,
              tools: [for (final t in run.tools) t.spec],
            ),
          )
          .listen(
        _onEvent,
        onError: (Object e) {
          _sub?.cancel();
          _sub = null;
          final s = _s;
          if (e is ConfidentialException && s != null) {
            state = AsyncData(s.copyWith(
                attestation: () => e.report, protectionFailed: true));
          }
          _replyError = _asProviderError(e);
          error = e is ProviderException
              ? _withHint(e, history, run)
              : tr('Could not get a reply. Check the connection.');
          _endReply(MessageStatus.error);
        },
        onDone: () {
          if (_sub == null) return;
          _sub = null;
          _endReply(MessageStatus.complete);
        },
      );
    }
    final status = await done.future;
    final messages = _s?.messages ?? const <ChatMessage>[];
    final at = messages.lastIndexWhere((m) => m.id == blank.id);
    if (at < 0) return null;
    final m = messages[at].copyWith(
        status: status, error: error == null ? null : () => error);
    _setMessages([...messages]..[at] = m);
    await _repo?.saveMessage(m);
    if (ref.mounted) await ref.read(conversationsProvider.notifier).reload();
    return m;
  }

  static ProviderException _asProviderError(Object e) => e is ProviderException
      ? e
      : ProviderException(tr('Could not get a reply.'));

  void _endReply(MessageStatus status) {
    final reply = _reply;
    if (reply != null && !reply.isCompleted) reply.complete(status);
  }

  /// Runs the calls one after another, so that the user sees and allows them
  /// in order.
  Future<void> _runTools(_Run run, ChatMessage reply) async {
    for (final call in reply.toolCalls) {
      if (run.cancelled) return;
      final (output, status) = _wasSpokenTo(run)
          ? _skipped
          : await _runTool(
          run.tools, call, run.cancelSignal, () => run.cancelled, (text) {
        final s = _s;
        if (s == null || run.cancelled) return;
        state = AsyncData(
            s.copyWith(toolOutput: {...s.toolOutput, call.id: text}));
      }, steered: run.steered);
      if (!ref.mounted) return;
      await _addMessage(fileData: [
        for (final (_, stored) in output.files) stored,
      ], ChatMessage(
        id: newId(),
        conversationId: conversationId,
        role: MessageRole.tool,
        content: shorten(output.text, _maxToolText),
        createdAt: DateTime.now(),
        images: output.images,
        files: [for (final (file, _) in output.files) file],
        toolResult: ToolResultInfo(callId: call.id, status: status),
      ));
    }
  }

  static const _skipped = (
    ToolOutput('Not run: the user wrote a new message first. Read it, then '
        'decide whether this is still needed.'),
    ToolStatus.stopped
  );

  Future<(ToolOutput, ToolStatus)> _runTool(
      List<AgentTool> tools,
      ToolCall call,
      Future<void> cancelSignal,
      bool Function() cancelled,
      void Function(String text) onProgress,
      {SubAgent? agent, Future<void>? steered}) async {
    const stopped =
        (ToolOutput('Stopped by the user.'), ToolStatus.stopped);
    (ToolOutput, ToolStatus) failed(String text) =>
        (ToolOutput.error(text), ToolStatus.error);
    final tool = tools.where((t) => t.spec.name == call.name).firstOrNull;
    if (tool == null) return failed('There is no tool "${call.name}".');
    final Map<String, Object?> args;
    try {
      final json =
          call.arguments.trim().isEmpty ? const {} : jsonDecode(call.arguments);
      args = (json as Map).cast<String, Object?>();
    } catch (_) {
      return failed('The arguments are not a valid JSON object.');
    }
    if (tool.rule case final rule?) {
      final settings = await ref.read(agentSettingsProvider.future);
      final allowed =
          ref.read(chatAllowancesProvider)[conversationId]?.contains(rule) ??
              false;
      final choice = settings.rule(rule);
      if (choice == RuleChoice.deny) {
        return (
          const ToolOutput('The rules in the app settings forbid this.'),
          ToolStatus.denied
        );
      }
      if (choice == RuleChoice.ask && !allowed) {
        final ok = await _askPermission(
            ToolApproval(
                call: call, rule: rule, tool: tool, agent: agent?.name),
            cancelSignal,
            steered);
        if (cancelled()) return stopped;
        if (ok == null) return _skipped;
        if (!ok) {
          return (
            const ToolOutput('The user did not allow this.'),
            ToolStatus.denied
          );
        }
      }
    }
    final repo = _repo;
    final stored = <StoredFile>[];
    Future<void> discard() async {
      for (final file in stored) {
        await repo?.discardFile(file);
      }
    }

    try {
      final work = tool.run(
        args,
        ToolContext(
            cancelled: cancelSignal,
            onProgress: onProgress,
            storeFile: (data) async {
              if (repo == null) {
                throw StorageException(tr('The storage is locked.'));
              }
              final file = await repo.storeFile(data);
              stored.add(file);
              return file;
            }),
      );
      final output =
          await Future.any([work, cancelSignal.then((_) => null)]);
      if (output == null) {
        work.then((_) => discard(), onError: (_) => discard()).ignore();
        return stopped;
      }
      return (output, output.isError ? ToolStatus.error : ToolStatus.ok);
    } catch (e) {
      return failed('The tool failed: $e');
    }
  }

  /// Several subagents can ask at once: the user sees one request at a time.
  Future<bool?> _askPermission(ToolApproval approval,
      Future<void> cancelSignal, Future<void>? steered) async {
    if (_s == null) return false;
    final pending = _PendingApproval(approval);
    _approvals.add(pending);
    _showApproval();
    ref.read(backgroundWorkProvider).needsUser();
    final ok = await Future.any<bool?>([
      pending.answer.future,
      cancelSignal.then((_) => false),
      if (steered != null) steered.then((_) => null),
    ]);
    _approvals.remove(pending);
    _showApproval();
    return ok;
  }

  void _showApproval() {
    final s = _s;
    final first = _approvals.firstOrNull?.approval;
    if (s != null && s.approval != first) {
      state = AsyncData(s.copyWith(approval: () => first));
    }
  }

  /// Models without vision or tools reject the whole request, each in its own
  /// words.
  static String _withHint(
          ProviderException e, List<ChatMessage> sent, _Run run) =>
      [
        e.message,
        if (e.message.contains('reasoning_content')) ...[
          if (run.choice.provider.canReturnReasoning &&
              !run.choice.provider.returnsReasoning)
            tr('Turn on “Return reasoning” in the settings of this provider.'),
        ] else if (const {400, 404, 415, 422}.contains(e.statusCode)) ...[
          if (sent.any((m) => m.images.isNotEmpty))
            tr('The chat has photos: this model may not accept them. '
                'Choose another one or delete the messages with photos.'),
          if (run.tools.isNotEmpty &&
              sent.lastOrNull?.role == MessageRole.user)
            tr('Tools are on in this chat: this model may not be able to '
                'use them. Choose another one or turn the tools off.'),
        ],
      ].join('\n');

  void _onEvent(ChatEvent e) {
    final s = _s;
    if (s == null || s.messages.isEmpty) return;
    switch (e) {
      case TextDelta(:final text):
        _updateReply((m) => m.copyWith(content: m.content + text));
      case ReasoningDelta(:final text):
        _updateReply((m) => m.copyWith(reasoning: m.reasoning + text));
      case ToolCallEvent(:final call):
        _updateReply((m) => m.copyWith(toolCalls: [...m.toolCalls, call]));
      case ReplayEvent(:final data):
        _updateReply((m) => m.copyWith(replay: () => data));
      case AttestationEvent(:final report):
        state = AsyncData(
            s.copyWith(
                attestation: () => report,
                isVerifying: false,
                protectionFailed: !report.ok));
      case TruncatedEvent():
        _updateReply((m) =>
            m.copyWith(error: () => tr('The reply was cut short: the token '
                'limit was reached.')));
    }
  }

  void _updateReply(ChatMessage Function(ChatMessage) f) {
    final s = _s!;
    final at = s.messages.lastIndexWhere((m) => m.id == _replyId);
    if (at < 0) return;
    final m = f(s.messages[at]);
    state = AsyncData(s.copyWith(
      isVerifying: false,
      messages: [...s.messages]..[at] = m,
    ));
    final now = DateTime.now();
    if (now.difference(_lastFlush) > const Duration(seconds: 2)) {
      _lastFlush = now;
      unawaited(_repo?.saveMessage(m));
    }
  }

  void _setMessages(List<ChatMessage> m) {
    final s = _s;
    if (s != null) state = AsyncData(s.copyWith(messages: m));
  }
}

/// One answer: from the user's message to the end of the model's work.
class _Run {
  _Run(this.choice, this.conversation)
      : systemPrompt = conversation.systemPrompt;
  ModelChoice choice;

  /// As it was at the start: changes apply to the next message.
  Conversation conversation;
  String systemPrompt;
  List<AgentTool> tools = const [];

  final _cancel = Completer<void>();
  final done = Completer<void>();

  final compactor = Compactor();

  /// About how many tokens the last request had.
  int used = 0;
  final started = DateTime.now();

  /// The unfinished message that the next request goes on with.
  ChatMessage? resumed;

  /// What the chat holds before the messages that are loaded.
  List<ChatMessage>? earlier;

  /// The user's messages the model has been given.
  final heard = <String>{};
  bool usedBrowser = false;

  var _steer = Completer<void>();
  bool cut = false;
  Future<void> get steered => _steer.future;

  void steer() {
    if (!_steer.isCompleted) _steer.complete();
  }

  void listen(List<ChatMessage> messages) {
    heard.addAll([
      for (final m in messages)
        if (m.role == MessageRole.user) m.id,
    ]);
    if (_steer.isCompleted) _steer = Completer();
  }

  bool get hasAgents => conversation.tools.contains(ToolGroup.agents);
  bool get cancelled => _cancel.isCompleted;
  Future<void> get cancelSignal => _cancel.future;

  void cancel() {
    if (!cancelled) _cancel.complete();
  }
}

class _Dropped implements Exception {
  const _Dropped();
}

class _PendingApproval {
  _PendingApproval(this.approval);
  final ToolApproval approval;
  final answer = Completer<bool>();
}

/// The side of a chat that its subagents see.
class _Host implements AgentHost {
  _Host(this._chat, this._ref);
  final ChatController _chat;
  final Ref _ref;
  final _providers = Expando<ProviderConfig>();

  @override
  Stream<ChatEvent> askModel(SubAgent agent, ChatRequest request) async* {
    final run = _chat._run;
    if (run == null) {
      throw ProviderException(tr('The work was stopped.'));
    }
    final provider = await _ref
        .read(providersProvider.notifier)
        .ready(_providers[agent] ??= run.choice.provider);
    yield* _ref.read(chatServiceProvider).send(provider, request);
  }

  @override
  int? compactLimitOf(SubAgent agent) => compactLimit(
      chosen: agent.compactAt ?? _chat._s?.conversation.compactAt,
      contextLength: (_providers[agent] ??= _chat._run?.choice.provider)
          ?.enabledModels
          .where((m) => m.id == agent.model)
          .firstOrNull
          ?.contextLength);

  @override
  bool returnsReasoning(SubAgent agent) =>
      (_providers[agent] ??= _chat._run?.choice.provider)?.returnsReasoning ??
      false;

  @override
  int? get imageLimit => _chat._s?.conversation.imageLimit;

  @override
  Future<(ToolOutput, ToolStatus)> runAgentTool(
      SubAgent agent, ToolCall call, Future<void> cancelled) {
    var over = false;
    unawaited(cancelled.then((_) => over = true));
    final tool = agent.tools.where((t) => t.spec.name == call.name).firstOrNull;
    _chat._team.setActivity(agent, callTitle(call, tool));
    return _chat._runTool(
        agent.tools, call, cancelled, () => over || !_ref.mounted, (_) {},
        agent: agent);
  }
}
