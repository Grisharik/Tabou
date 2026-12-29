import 'package:flutter/foundation.dart';

import 'tools.dart';

/// Wire format spoken by a provider.
enum ApiKind { openai, anthropic }

/// How requests to a provider are protected.
///
/// Everything except [standard] fails closed: if attestation or encryption
/// cannot be completed the request is never sent.
enum PrivacyMode {
  /// Ordinary HTTPS. The provider sees plaintext.
  standard,

  /// dstack-style TEE (Phala, RedPill, NEAR): the attestation report is
  /// verified before sending, the body itself travels over plain HTTPS.
  teeAttested,

  /// Venice per-message E2EE: secp256k1 ECDH + HKDF + AES-256-GCM.
  veniceE2ee,

  /// NEAR AI Cloud E2EE v4: the whole request JSON in one padded envelope.
  nearE2ee,

  /// Tinfoil: attested enclave + EHBP (HPKE-encrypted HTTP bodies).
  tinfoilE2ee,

  /// Enclave42: attested TDX key per request, ML-KEM-768 + ChaCha20-Poly1305.
  enclave42E2ee,

  /// Prem: X-Wing + XChaCha20-Poly1305 to a key that is not attested, plus an
  /// attested backend for every request.
  premE2ee;

  bool get isEndToEnd =>
      this == veniceE2ee ||
      this == nearE2ee ||
      this == tinfoilE2ee ||
      this == enclave42E2ee ||
      this == premE2ee;
  bool get isConfidential => this != standard;
}

@immutable
class ModelInfo {
  const ModelInfo({
    required this.id,
    this.displayName,
    this.enabled = false,
    this.contextLength,
    this.supportsTee = false,
    this.supportsE2ee = false,
  });

  final String id;
  final String? displayName;

  /// Whether the user wants to see this model in the selector.
  final bool enabled;
  final int? contextLength;

  /// Capabilities advertised by the provider's model list (not proof).
  final bool supportsTee;
  final bool supportsE2ee;

  String get label => displayName ?? id;

  ModelInfo copyWith({bool? enabled}) => ModelInfo(
        id: id,
        displayName: displayName,
        enabled: enabled ?? this.enabled,
        contextLength: contextLength,
        supportsTee: supportsTee,
        supportsE2ee: supportsE2ee,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'displayName': displayName,
        'enabled': enabled,
        'contextLength': contextLength,
        'supportsTee': supportsTee,
        'supportsE2ee': supportsE2ee,
      };

  factory ModelInfo.fromJson(Map<String, Object?> j) => ModelInfo(
        id: j['id']! as String,
        displayName: j['displayName'] as String?,
        enabled: j['enabled'] as bool? ?? false,
        contextLength: j['contextLength'] as int?,
        supportsTee: j['supportsTee'] as bool? ?? false,
        supportsE2ee: j['supportsE2ee'] as bool? ?? false,
      );
}

/// A signed-in account that is used instead of an API key.
@immutable
class Account {
  const Account({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
  });
  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;

  Map<String, Object?> toJson() => {
        'accessToken': accessToken,
        'refreshToken': refreshToken,
        'expiresAt': expiresAt.millisecondsSinceEpoch,
      };

  factory Account.fromJson(Map<String, Object?> j) => Account(
        accessToken: j['accessToken']! as String,
        refreshToken: j['refreshToken']! as String,
        expiresAt:
            DateTime.fromMillisecondsSinceEpoch(j['expiresAt']! as int),
      );
}

@immutable
class ProviderConfig {
  const ProviderConfig({
    required this.id,
    required this.name,
    required this.kind,
    required this.baseUrl,
    this.apiKey = '',
    this.privacy = PrivacyMode.standard,
    this.models = const [],
    this.grokSubscription = false,
    this.returnReasoning,
    this.account,
  });

  final String id;
  final String name;
  final ApiKind kind;

  /// Includes the version segment and has no trailing slash, e.g.
  /// `https://api.openai.com/v1`, `https://api.anthropic.com/v1`.
  final String baseUrl;
  final String apiKey;
  final PrivacyMode privacy;
  final List<ModelInfo> models;

  /// Uses the Grok subscription of [account] instead of an API key.
  final bool grokSubscription;

  final bool? returnReasoning;

  bool get canReturnReasoning =>
      kind == ApiKind.openai && privacy != PrivacyMode.veniceE2ee;

  bool get returnsReasoning {
    if (!canReturnReasoning) return false;
    final host = Uri.tryParse(baseUrl)?.host ?? '';
    return returnReasoning ??
        (host == 'deepseek.com' || host.endsWith('.deepseek.com'));
  }

  /// Null until the user has signed in.
  final Account? account;

  List<ModelInfo> get enabledModels =>
      models.where((m) => m.enabled).toList(growable: false);

  ProviderConfig copyWith({
    String? name,
    ApiKind? kind,
    String? baseUrl,
    String? apiKey,
    PrivacyMode? privacy,
    List<ModelInfo>? models,
    Account? Function()? account,
  }) =>
      ProviderConfig(
        id: id,
        name: name ?? this.name,
        kind: kind ?? this.kind,
        baseUrl: baseUrl ?? this.baseUrl,
        apiKey: apiKey ?? this.apiKey,
        privacy: privacy ?? this.privacy,
        models: models ?? this.models,
        grokSubscription: grokSubscription,
        returnReasoning: returnReasoning,
        account: account == null ? this.account : account(),
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'kind': kind.name,
        'baseUrl': baseUrl,
        'apiKey': apiKey,
        'privacy': privacy.name,
        'models': [for (final m in models) m.toJson()],
        if (grokSubscription) 'grokSubscription': true,
        'returnReasoning': ?returnReasoning,
        'account': ?account?.toJson(),
      };

  factory ProviderConfig.fromJson(Map<String, Object?> j) => ProviderConfig(
        id: j['id']! as String,
        name: j['name']! as String,
        kind: ApiKind.values.byName(j['kind']! as String),
        baseUrl: j['baseUrl']! as String,
        apiKey: j['apiKey'] as String? ?? '',
        privacy: PrivacyMode.values.byName(j['privacy'] as String? ?? 'standard'),
        models: [
          for (final m in (j['models'] as List? ?? const []))
            ModelInfo.fromJson((m as Map).cast<String, Object?>()),
        ],
        grokSubscription: j['grokSubscription'] as bool? ?? false,
        returnReasoning: j['returnReasoning'] as bool?,
        account: j['account'] == null
            ? null
            : Account.fromJson((j['account']! as Map).cast<String, Object?>()),
      );
}

/// A provider + model pair.
@immutable
class ModelRef {
  const ModelRef(this.providerId, this.modelId);
  final String providerId;
  final String modelId;

  @override
  bool operator ==(Object other) =>
      other is ModelRef &&
      other.providerId == providerId &&
      other.modelId == modelId;
  @override
  int get hashCode => Object.hash(providerId, modelId);
}

@immutable
class SystemPrompt {
  const SystemPrompt({
    required this.id,
    required this.name,
    required this.content,
    this.isDefault = false,
  });
  final String id;
  final String name;
  final String content;

  /// Applied to new chats. At most one prompt is the default.
  final bool isDefault;

  SystemPrompt copyWith({String? name, String? content, bool? isDefault}) =>
      SystemPrompt(
        id: id,
        name: name ?? this.name,
        content: content ?? this.content,
        isDefault: isDefault ?? this.isDefault,
      );
}

/// Whether the model should think before it answers.
enum ThinkingMode {
  /// Nothing is sent; the model does what it does by default.
  auto,
  off,
  on,
}

@immutable
class Conversation {
  const Conversation({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    this.systemPrompt = '',
    this.model,
    this.pinned = false,
    this.temperature,
    this.maxTokens,
    this.thinking = ThinkingMode.auto,
    this.tools = const {},
    this.compactAt,
    this.imageLimit,
    this.preview = '',
  });
  final String id;

  /// Empty until the first message is sent.
  final String title;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// The text itself, copied from a [SystemPrompt] or typed by hand.
  final String systemPrompt;
  final ModelRef? model;
  final bool pinned;
  final double? temperature;
  final int? maxTokens;
  final ThinkingMode thinking;

  /// Tokens after which the older part is compressed: null for the usual size,
  /// 0 for never.
  final int? compactAt;
  final int? imageLimit;

  /// What the model may use in this chat.
  final Set<ToolGroup> tools;

  /// Beginning of the last message. Filled in by the repository on read.
  final String preview;

  Conversation copyWith({
    String? title,
    DateTime? updatedAt,
    String? systemPrompt,
    ModelRef? model,
    bool? pinned,
    double? Function()? temperature,
    int? Function()? maxTokens,
    ThinkingMode? thinking,
    int? Function()? compactAt,
    int? Function()? imageLimit,
    Set<ToolGroup>? tools,
    String? preview,
  }) =>
      Conversation(
        id: id,
        title: title ?? this.title,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        systemPrompt: systemPrompt ?? this.systemPrompt,
        model: model ?? this.model,
        pinned: pinned ?? this.pinned,
        temperature: temperature != null ? temperature() : this.temperature,
        maxTokens: maxTokens != null ? maxTokens() : this.maxTokens,
        thinking: thinking ?? this.thinking,
        compactAt: compactAt != null ? compactAt() : this.compactAt,
        imageLimit: imageLimit != null ? imageLimit() : this.imageLimit,
        tools: tools ?? this.tools,
        preview: preview ?? this.preview,
      );
}

enum MessageRole {
  user,
  assistant,

  /// The result of a tool call; see [ChatMessage.toolResult].
  tool,
}

enum MessageStatus { complete, streaming, stopped, error }

/// A photo in a message, already scaled down: a JPEG without metadata.
@immutable
class ChatImage {
  const ChatImage(
      {required this.bytes, required this.width, required this.height});
  static const mimeType = 'image/jpeg';

  final Uint8List bytes;
  final int width;
  final int height;
}

/// A file the model sent to the user, or the user to the model. The content stays in the database until
/// it is needed: see [ChatRepository.fileData].
@immutable
class ChatFile {
  const ChatFile(
      {required this.name,
      required this.size,
      this.width,
      this.height,
      this.caption = ''});
  final String name;

  /// What the sender says about it, in a few words.
  final String caption;

  /// In bytes.
  final int size;

  /// Set for a picture the app can show.
  final int? width, height;

  bool get isImage => width != null && height != null;
}

@immutable
class StoredFile {
  const StoredFile(
      {required this.id,
      required this.key,
      required this.size,
      required this.head});
  final String id;
  final Uint8List key;
  final int size;
  final Uint8List head;
}

@immutable
class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.conversationId,
    required this.role,
    required this.content,
    required this.createdAt,
    this.reasoning = '',
    this.status = MessageStatus.complete,
    this.error,
    this.modelId,
    this.privacy = PrivacyMode.standard,
    this.edited = false,
    this.images = const [],
    this.files = const [],
    this.toolCalls = const [],
    this.toolResult,
    this.replay,
    this.isEvent = false,
    this.summaryOf,
    this.reaction,
  });
  final String id;
  final String conversationId;
  final MessageRole role;
  final String content;
  final DateTime createdAt;

  /// Visible chain-of-thought text, when the model returns it.
  final String reasoning;
  final MessageStatus status;
  final String? error;

  /// Model that produced an assistant message.
  final String? modelId;

  /// Protection in force when the message was sent/received.
  final PrivacyMode privacy;
  final bool edited;

  /// Set when the message is created and never changed.
  final List<ChatImage> images;

  /// Set when the message is created and never changed. The model gets only
  /// the names: the files of the user are in the folder of the chat.
  final List<ChatFile> files;

  /// What an assistant message asked to run. Each call has its own message
  /// with the result right after this one.
  final List<ToolCall> toolCalls;

  /// Set exactly when [role] is [MessageRole.tool].
  final ToolResultInfo? toolResult;

  /// What the provider wants back unchanged while a run with tools goes on,
  /// such as signed thinking. Not stored: later turns do without it.
  final Object? replay;

  /// A user message that the app wrote: news of the subagents.
  final bool isEvent;

  /// Set on a summary, which is also an event: the last message it covers. The
  /// model is given the summary instead of that part.
  final String? summaryOf;

  /// An emoji: the user's on a message of the model, the model's on a message
  /// of the user.
  final String? reaction;

  bool get isEmpty =>
      content.isEmpty &&
      images.isEmpty &&
      files.isEmpty &&
      toolCalls.isEmpty &&
      toolResult == null;

  ChatMessage copyWith({
    String? content,
    String? reasoning,
    MessageStatus? status,
    String? Function()? error,
    bool? edited,
    List<ChatImage>? images,
    List<ToolCall>? toolCalls,
    Object? Function()? replay,
    String? Function()? reaction,
  }) =>
      ChatMessage(
        id: id,
        conversationId: conversationId,
        role: role,
        content: content ?? this.content,
        createdAt: createdAt,
        reasoning: reasoning ?? this.reasoning,
        status: status ?? this.status,
        error: error != null ? error() : this.error,
        modelId: modelId,
        privacy: privacy,
        edited: edited ?? this.edited,
        images: images ?? this.images,
        files: files,
        toolCalls: toolCalls ?? this.toolCalls,
        toolResult: toolResult,
        replay: replay != null ? replay() : this.replay,
        isEvent: isEvent,
        summaryOf: summaryOf,
        reaction: reaction != null ? reaction() : this.reaction,
      );
}

List<ChatMessage> withReasoning(List<ChatMessage> messages) => [
      for (final m in messages)
        m.role != MessageRole.assistant || m.replay != null
            ? m
            : m.copyWith(
                replay: () => {
                      'reasoning_content':
                          m.reasoning.isEmpty ? ' ' : m.reasoning,
                    }),
    ];

enum AppThemeMode { system, light, dark }

/// Someone other than the provider that is asked while an enclave is checked.
/// They never get messages, keys or the name of the model.
enum CheckSource { intel, amd, nvidia, registries }

/// How thoroughly enclaves are checked and who may be asked about them.
@immutable
class VerifyPolicy {
  const VerifyPolicy({
    this.strict = false,
    this.disabled = const {},
    this.reuse = const Duration(hours: 12),
  });

  /// How long a passed check stays good. Messages are encrypted to the checked
  /// key all that time; a server that lost the key is checked again at once.
  final Duration reuse;

  /// Refuse a server when a check the app knows how to make could not be made
  /// or ended with a warning. Sources the user turned off do not count.
  final bool strict;
  final Set<CheckSource> disabled;

  bool allows(CheckSource source) => !disabled.contains(source);

  VerifyPolicy copyWith({
    bool? strict,
    Set<CheckSource>? disabled,
    Duration? reuse,
  }) =>
      VerifyPolicy(
        reuse: reuse ?? this.reuse,
        strict: strict ?? this.strict,
        disabled: disabled ?? this.disabled,
      );
}

@immutable
class AppSettings {
  const AppSettings({
    this.theme = AppThemeMode.system,
    this.autoLock = const Duration(minutes: 1),
    this.lastModel,
    this.verify = const VerifyPolicy(),
  });
  final AppThemeMode theme;
  final VerifyPolicy verify;

  /// How long the app may stay in background before it locks. Only has an
  /// effect when a passphrase is set.
  final Duration autoLock;

  /// Preselected in new chats.
  final ModelRef? lastModel;

  AppSettings copyWith({
    AppThemeMode? theme,
    Duration? autoLock,
    ModelRef? lastModel,
    VerifyPolicy? verify,
  }) =>
      AppSettings(
        theme: theme ?? this.theme,
        autoLock: autoLock ?? this.autoLock,
        lastModel: lastModel ?? this.lastModel,
        verify: verify ?? this.verify,
      );

  Map<String, Object?> toJson() => {
        'theme': theme.name,
        'autoLockSeconds': autoLock.inSeconds,
        'lastProvider': lastModel?.providerId,
        'lastModel': lastModel?.modelId,
        'strictChecks': verify.strict,
        'checkReuseMinutes': verify.reuse.inMinutes,
        'checkSourcesOff': [for (final s in verify.disabled) s.name],
      };

  factory AppSettings.fromJson(Map<String, Object?> j) => AppSettings(
        theme: AppThemeMode.values.byName(j['theme'] as String? ?? 'system'),
        autoLock: Duration(seconds: j['autoLockSeconds'] as int? ?? 60),
        lastModel: j['lastProvider'] is String && j['lastModel'] is String
            ? ModelRef(j['lastProvider']! as String, j['lastModel']! as String)
            : null,
        verify: VerifyPolicy(
          strict: j['strictChecks'] == true,
          reuse: Duration(minutes: j['checkReuseMinutes'] as int? ?? 12 * 60),
          disabled: {
            if (j['checkSourcesOff'] case final List<Object?> off)
              for (final s in CheckSource.values)
                if (off.contains(s.name)) s,
          },
        ),
      );
}

enum CheckStatus { passed, failed, skipped }

/// One verification step, shown to the user as is.
@immutable
class AttestationCheck {
  const AttestationCheck(this.title, this.status, [this.detail = '']);

  /// Translated, user-facing.
  final String title;
  final CheckStatus status;
  final String detail;
}

@immutable
class AttestationReport {
  const AttestationReport({
    required this.mode,
    required this.modelId,
    required this.checks,
    required this.verifiedAt,
    this.hardware = '',
    this.keyFingerprint = '',
  });
  final PrivacyMode mode;
  final String modelId;

  /// Must never claim more than was cryptographically checked on this device:
  /// anything not checked is listed as [CheckStatus.skipped].
  final List<AttestationCheck> checks;
  final DateTime verifiedAt;

  /// E.g. `Intel TDX`, `AMD SEV-SNP`, `Intel TDX + NVIDIA CC`.
  final String hardware;

  /// SHA-256 hex of the enclave key that messages are encrypted to.
  final String keyFingerprint;

  bool get ok => checks.every((c) => c.status != CheckStatus.failed);
}
