import 'dart:convert';
import 'dart:typed_data';

import '../core/models.dart';
import '../core/tools.dart';

/// Something the model can do. Implementations never check rules or ask the
/// user; the chat controller does that before [run].
abstract interface class AgentTool {
  ToolSpec get spec;

  ToolGroup get group;

  /// Null for actions that need no permission, such as reading the open page.
  RuleKey? get rule;

  /// One short line for the user: what this call does.
  String title(Map<String, Object?> args);

  /// The full text of what would run, shown before the user allows it and in
  /// the opened card: the command, the address, the arguments.
  String detail(Map<String, Object?> args);

  /// Runs to the end. Failures the model can react to are returned as
  /// [ToolOutput.error], in English like every text for the model.
  Future<ToolOutput> run(Map<String, Object?> args, ToolContext context);
}

class ToolContext {
  ToolContext(
      {required this.cancelled, required this.onProgress, this.storeFile});

  /// Completes when the user stops the run. The tool must then end promptly
  /// and leave nothing running that belongs to this call.
  final Future<void> cancelled;

  /// Replaces the live output shown in the card.
  final void Function(String text) onProgress;

  final Future<StoredFile> Function(Stream<Uint8List> data)? storeFile;
}

/// One line for the user about [call]; falls back to its name.
String callTitle(ToolCall call, AgentTool? tool) {
  if (tool == null) return call.name;
  try {
    return tool.title(call.arguments.trim().isEmpty
        ? const {}
        : (jsonDecode(call.arguments) as Map).cast<String, Object?>());
  } catch (_) {
    return call.name;
  }
}
