import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../core/contracts.dart';
import '../core/models.dart';
import '../core/tools.dart';
import '../l10n/l10n.dart';
import 'errors.dart';
import 'sse.dart';

/// Turns the events of one streamed reply into [ChatEvent]s.
abstract class ReplyParser {
  /// The server said it has nothing more to send.
  bool done = false;

  /// The reply reached a proper end; a stream that closes without it was cut.
  bool complete = false;

  List<ChatEvent> add(SseEvent event);

  /// A reply sent as one JSON document instead of a stream.
  List<ChatEvent> addMessage(Object? json);
}

http.Request jsonPost(Uri uri, Map<String, String> headers, Object body) =>
    http.Request('POST', uri)
      ..headers.addAll({
        'content-type': 'application/json',
        'accept': 'text/event-stream',
        ...headers,
      })
      ..bodyBytes = utf8.encode(jsonEncode(body));

Map<String, Object?> jsonObject(Object? value) => value is Map
    ? value.cast<String, Object?>()
    : throw const FormatException('not an object');

int? asInt(Object? v) => switch (v) {
      num() => v.toInt(),
      String() => int.tryParse(v),
      _ => null,
    };

String? nonEmpty(Object? v) => v is String && v.isNotEmpty ? v : null;

void throwIfError(Map<String, Object?> json) {
  final error = json['error'];
  if (error == null) return;
  final text = errorText(error);
  throw ServerError(text.isEmpty ? tr('no description') : text);
}

/// Models sorted by label, one per id.
List<ModelInfo> sortedModels(Iterable<ModelInfo> models) {
  final byId = {for (final m in models) m.id: m};
  return byId.values.toList()
    ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
}

final _random = Random.secure();

/// [id] unless it is missing or already [used]: results are matched to calls by
/// id across the whole chat, and some servers number their calls from zero in
/// every reply. The answer is added to [used].
String uniqueCallId(String id, Set<String> used) {
  var out = id;
  while (out.isEmpty || !used.add(out)) {
    out = 'call_${[
      for (var i = 0; i < 12; i++)
        _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join()}';
  }
  return out;
}

/// The ids of every call in [history].
Set<String> callIds(List<ChatMessage> history) => {
      for (final m in history)
        for (final ToolCall call in m.toolCalls) call.id,
    };
