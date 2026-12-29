import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'models.dart';
import 'tools.dart';

// ---------------------------------------------------------------- storage

enum VaultStatus {
  /// No passphrase; the device keystore alone opens the database.
  open,

  /// A passphrase is set and has not been entered yet.
  locked,

  /// A passphrase is set and the database is open.
  unlocked,
}

class WrongPassphraseException implements Exception {
  const WrongPassphraseException();
}

/// Owns the database key and the open database.
abstract interface class Vault {
  VaultStatus get status;

  /// Null while [VaultStatus.locked].
  ChatRepository? get repository;

  /// Called once at startup. Creates the key and database on first launch and
  /// opens the database right away when there is no passphrase.
  Future<void> initialize();

  /// Throws [WrongPassphraseException].
  Future<void> unlock(String passphrase);

  /// Whether [passphrase] is the current one, without changing anything.
  Future<bool> checkPassphrase(String passphrase);

  /// Closes the database and drops the key from memory. No-op without a
  /// passphrase.
  Future<void> lock();

  /// Sets or changes the passphrase. Must be called while open/unlocked.
  Future<void> setPassphrase(String passphrase);
  Future<void> removePassphrase();

  /// Irreversibly destroys the key and the database, then starts empty.
  Future<void> wipe();
}

abstract interface class ChatRepository {
  /// Pinned first, then by [Conversation.updatedAt] descending.
  Future<List<Conversation>> conversations();

  /// Matches titles and message text, case-insensitively (incl. Cyrillic).
  Future<List<Conversation>> searchConversations(String query);
  Future<void> saveConversation(Conversation c);
  Future<void> deleteConversation(String id);

  /// Oldest first. With [limit] only the last ones, and with [before] those
  /// that come before that message.
  Future<List<ChatMessage>> messages(String conversationId,
      {int? limit, String? before});

  /// [fileData] is the content of [ChatMessage.files], given once, when the
  /// message is created.
  Future<void> saveMessage(ChatMessage m,
      {List<StoredFile> fileData = const []});

  Future<StoredFile> storeFile(Stream<Uint8List> data);
  Future<void> discardFile(StoredFile file);

  Future<Stream<Uint8List>?> openFile(String messageId, int position);

  /// The content of one of [ChatMessage.files]; null when it is gone.
  Future<Uint8List?> fileData(String messageId, int position);
  Future<void> deleteMessage(String id);

  /// Deletes every message that comes after [messageId] in its chat, and
  /// [messageId] itself when [inclusive].
  Future<void> deleteMessagesFrom(String conversationId, String messageId,
      {required bool inclusive});

  Future<List<ProviderConfig>> providers();
  Future<void> saveProvider(ProviderConfig p);
  Future<void> deleteProvider(String id);

  Future<List<SystemPrompt>> systemPrompts();

  /// When [SystemPrompt.isDefault] is true, clears the flag on the others.
  Future<void> saveSystemPrompt(SystemPrompt p);
  Future<void> deleteSystemPrompt(String id);

  Future<AppSettings> settings();
  Future<void> saveSettings(AppSettings s);

  Future<AgentSettings> agentSettings();
  Future<void> saveAgentSettings(AgentSettings s);
}

// ---------------------------------------------------------------- network

class ChatRequest {
  const ChatRequest({
    required this.modelId,
    required this.messages,
    this.systemPrompt = '',
    this.temperature,
    this.maxTokens,
    this.thinking = ThinkingMode.auto,
    this.tools = const [],
  });
  final String modelId;

  /// Oldest first; ends with a user message or with tool results. Every tool
  /// call is followed by its result, see [pairToolMessages].
  final List<ChatMessage> messages;
  final String systemPrompt;
  final double? temperature;
  final int? maxTokens;
  final ThinkingMode thinking;
  final List<ToolSpec> tools;
}

sealed class ChatEvent {
  const ChatEvent();
}

class TextDelta extends ChatEvent {
  const TextDelta(this.text);
  final String text;
}

class ReasoningDelta extends ChatEvent {
  const ReasoningDelta(this.text);
  final String text;
}

/// A complete tool call. Partial ones are never emitted: a reply that breaks
/// off in the middle of a call ends with an error or [TruncatedEvent].
class ToolCallEvent extends ChatEvent {
  const ToolCallEvent(this.call);
  final ToolCall call;
}

/// Sent at the end of a reply with tool calls when the provider needs data
/// back; see [ChatMessage.replay].
class ReplayEvent extends ChatEvent {
  const ReplayEvent(this.data);
  final Object data;
}

/// Emitted once, before any text, for confidential providers.
class AttestationEvent extends ChatEvent {
  const AttestationEvent(this.report);
  final AttestationReport report;
}

/// The reply hit the token limit.
class TruncatedEvent extends ChatEvent {
  const TruncatedEvent();
}

/// Any failure talking to a provider. [message] is translated and user-facing;
/// it never contains the API key.
class ProviderException implements Exception {
  const ProviderException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
  @override
  String toString() => message;
}

/// Attestation or encryption failed, nothing (or nothing more) was sent.
class ConfidentialException extends ProviderException {
  const ConfidentialException(super.message, {this.report});
  final AttestationReport? report;
}

abstract interface class ChatService {
  /// Streams the reply. Cancelling the subscription aborts the connection.
  /// Errors arrive as [ProviderException].
  Stream<ChatEvent> send(ProviderConfig provider, ChatRequest request);

  /// Models offered by the provider, all with `enabled: false`.
  Future<List<ModelInfo>> fetchModels(ProviderConfig provider);

  /// Runs attestation without sending a message.
  Future<AttestationReport> verify(ProviderConfig provider, String modelId);
}

/// Adds attestation and body encryption underneath the ordinary API adapters.
abstract interface class ConfidentialGateway {
  /// Wraps [inner] for a provider whose privacy is not `standard`.
  ///
  /// The caller sends a normal plaintext `POST {baseUrl}/chat/completions`
  /// with `stream: true` and reads a normal plaintext SSE response; the
  /// returned client attests, encrypts and decrypts in between. It throws
  /// [ConfidentialException] instead of ever falling back to plaintext.
  /// `GET {baseUrl}/models` passes through untouched.
  http.Client wrap(
    ProviderConfig provider,
    http.Client inner, {
    required void Function(AttestationReport report) onAttestation,
  });

  Future<AttestationReport> verify(
      ProviderConfig provider, String modelId, http.Client inner);
}
