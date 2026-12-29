import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tabou/agent/agent_providers.dart';
import 'package:tabou/agent/agent_tool.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/tools.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/main.dart';
import 'package:tabou/state/agent_state.dart';
import 'package:tabou/state/app_state.dart';
import 'package:tabou/state/file_picker.dart';
import 'package:tabou/state/file_saver.dart';
import 'package:tabou/state/image_picker.dart';
import 'package:tabou/ui/chat/chat_screen.dart';
import 'package:tabou/ui/common/theme.dart';

import '../../support/fake_sandbox.dart';
import '../../support/fakes.dart';

const chatId = 'chat-1';

const provider = ProviderConfig(
  id: 'p',
  name: 'Local',
  kind: ApiKind.openai,
  baseUrl: 'https://example.invalid/v1',
  models: [
    ModelInfo(id: 'model-a', enabled: true),
    ModelInfo(id: 'model-b', enabled: true),
  ],
);

class FakePicker extends ImagePicker {
  List<ChatImage> images = const [];
  @override
  bool get isAvailable => true;
  @override
  Future<List<ChatImage>> pick(int limit) async => images.take(limit).toList();
}

/// A real picture. Call inside `tester.runAsync`.
Future<ChatImage> photo(int width, int height,
    [List<ui.Color> colors = const [Colors.teal, Colors.amber]]) async {
  final recorder = ui.PictureRecorder();
  final rect = Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
  Canvas(recorder).drawRect(
      rect, Paint()..shader = LinearGradient(colors: colors).createShader(rect));
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return ChatImage(
      bytes: data!.buffer.asUint8List(), width: width, height: height);
}

DraftFile draft(String name, Uint8List data) =>
    DraftFile(name, () => Stream.value(data), size: data.length);

class FakeFilePicker extends FilePicker {
  List<DraftFile> files = const [];
  @override
  bool get isAvailable => true;
  @override
  Future<List<DraftFile>> pick(int limit) async => files.take(limit).toList();
}

class FakeSaver extends FileSaver {
  final saved = <String, List<int>>{};
  @override
  Future<bool> save(String name, Stream<Uint8List> data) async {
    saved[name] = [await for (final part in data) ...part];
    return true;
  }
}

class Harness {
  Harness({this.providers = const [provider], this.tools = const []});
  final List<ProviderConfig> providers;
  final List<AgentTool> tools;
  final vault = FakeVault();
  final service = FakeChatService();
  final picker = FakePicker();
  final filePicker = FakeFilePicker();
  final home = Directory.systemTemp.createTempSync('tabou-chats');
  late final sandbox = FakeSandbox(chats: home.path);
  final saver = FakeSaver();

  Future<void> seed(List<ChatMessage> messages,
      {String title = 'Чат', Set<ToolGroup> groups = const {}}) async {
    final now = DateTime(2026, 1, 1);
    await vault.repo.saveConversation(Conversation(
        id: chatId,
        title: title,
        createdAt: now,
        updatedAt: now,
        tools: groups));
    for (final m in messages) {
      await vault.repo.saveMessage(m);
    }
  }

  Future<void> pump(WidgetTester tester,
      {Brightness brightness = Brightness.light, double textScale = 1}) async {
    addTearDown(() {
      if (home.existsSync()) home.deleteSync(recursive: true);
    });
    for (final p in providers) {
      await vault.repo.saveProvider(p);
    }
    await tester.pumpWidget(ProviderScope(
      overrides: [
        vaultProvider.overrideWithValue(vault),
        chatServiceProvider.overrideWithValue(service),
        fileSaverProvider.overrideWithValue(saver),
        imagePickerProvider.overrideWithValue(picker),
        filePickerProvider.overrideWithValue(filePicker),
        sandboxProvider.overrideWithValue(sandbox),
        agentToolsProvider.overrideWith((_, _) => tools),
      ],
      child: wrapGlass(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: const ChatScreen(conversationId: chatId),
      )),
    ));
    await settle(tester);
  }
}

/// The typing indicator repeats forever, so pumpAndSettle cannot be used.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

ChatMessage message(String id, MessageRole role, String content,
        {String reasoning = '',
        MessageStatus status = MessageStatus.complete,
        String? error}) =>
    ChatMessage(
      id: id,
      conversationId: chatId,
      role: role,
      content: content,
      reasoning: reasoning,
      status: status,
      error: error,
      createdAt: DateTime(2026, 1, 1),
    );

/// A tool that does what the test says.
class FakeTool implements AgentTool {
  FakeTool(
      {this.name = 'run_command',
      this.rule = RuleKey.command,
      this.group = ToolGroup.sandbox});
  final String name;
  @override
  final RuleKey? rule;
  @override
  final ToolGroup group;

  /// When set, a run waits for it.
  Completer<ToolOutput>? hold;
  String progress = '';
  ToolOutput output = const ToolOutput('готово: 3 файла');
  final runs = <Map<String, Object?>>[];

  @override
  ToolSpec get spec => ToolSpec(
      name: name, description: 'test', schema: const {'type': 'object'});
  @override
  String title(Map<String, Object?> args) => 'Команда ${args['command']}';
  @override
  String detail(Map<String, Object?> args) => args['command']! as String;
  @override
  Future<ToolOutput> run(
      Map<String, Object?> args, ToolContext context) async {
    runs.add(args);
    if (progress.isNotEmpty) context.onProgress(progress);
    return hold?.future ?? Future.value(output);
  }
}

ToolCallEvent call(String id, String command, {String name = 'run_command'}) =>
    ToolCallEvent(ToolCall(
        id: id,
        name: name,
        arguments: jsonEncode({'command': command})));
