import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/contracts.dart';
import '../core/models.dart';
import '../core/tools.dart';
import '../l10n/l10n.dart';
import 'agent_tool.dart';
import 'compaction.dart';

enum AgentPhase {
  working('Working'),
  done('Done'),
  failed('Error'),
  stopped('Stopped');

  const AgentPhase(this._label);
  final String _label;
  String get label => tr(_label);
}

/// A worker with its own conversation. Lives only in memory: what matters of
/// it is in the reports.
class SubAgent {
  SubAgent._({
    required this.id,
    required this.name,
    required this.task,
    required this.tools,
    required this.model,
    required this.systemPrompt,
    this.compactAt,
  });
  final String id, name, task, model, systemPrompt;
  final List<AgentTool> tools;

  /// The size chosen for its context, see [compactLimit].
  final int? compactAt;
  final _compactor = Compactor();
  int _nextId = 0;

  AgentPhase phase = AgentPhase.working;

  /// The step it is at, in words for the user.
  String activity = tr('Starting');
  int steps = 0;

  /// Its latest report, or why it failed.
  String report = '';
  final messages = <ChatMessage>[];
  final _inbox = <String>[];
  Completer<void> _cancel = Completer();

  bool get isWorking => phase == AgentPhase.working;
  bool get usesBrowser => tools.any((t) => t.group == ToolGroup.browser);
}

class AgentTeamException implements Exception {
  const AgentTeamException(this.message);
  final String message;
}

/// What the team needs from the chat it belongs to.
abstract interface class AgentHost {
  Stream<ChatEvent> askModel(SubAgent agent, ChatRequest request);

  /// How many tokens [agent] may send, null for no limit.
  int? compactLimitOf(SubAgent agent);

  int? get imageLimit;

  bool returnsReasoning(SubAgent agent);

  /// Checks the rules, asks the user if needed, and runs [call].
  Future<(ToolOutput, ToolStatus)> runAgentTool(
      SubAgent agent, ToolCall call, Future<void> cancelled);
}

/// The subagents of one chat.
class AgentTeam extends ChangeNotifier {
  AgentTeam(this._host, {Future<void> Function(Duration)? sleep})
      : _sleep = sleep ?? Future<void>.delayed;
  final AgentHost _host;
  final Future<void> Function(Duration) _sleep;

  static const maxWorking = 4;
  static const _maxSteps = 100;
  static const _maxToolText = 30000;

  final _agents = <SubAgent>[];
  List<SubAgent> get agents => List.unmodifiable(_agents);
  Iterable<SubAgent> get working => _agents.where((a) => a.isWorking);

  /// Finished ones the model of the chat has not heard of yet.
  final _news = <SubAgent>[];
  Completer<void> _wake = Completer();
  bool _disposed = false;

  bool get hasNews => _news.isNotEmpty;

  /// Completes when there is something new to tell the model.
  Future<void> get woken => _wake.future;
  void wake() {
    if (!_wake.isCompleted) _wake.complete();
  }

  List<SubAgent> takeNews() {
    final out = [..._news];
    _news.clear();
    if (_wake.isCompleted) _wake = Completer();
    return out;
  }

  SubAgent find(String id) => _agents.firstWhere((a) => a.id == id,
      orElse: () => throw AgentTeamException('There is no subagent "$id".'));

  void _checkRoom(bool browser) {
    if (working.length >= maxWorking) {
      throw const AgentTeamException('$maxWorking subagents work already. '
          'Wait for one to finish or stop one.');
    }
    final holder = working.where((a) => a.usesBrowser).firstOrNull;
    if (browser && holder != null) {
      throw AgentTeamException('The browser is in use by "${holder.name}" '
          '(${holder.id}). Wait for it or start this one without the '
          'browser.');
    }
  }

  SubAgent start({
    required String name,
    required String task,
    required List<AgentTool> tools,
    required String model,
    required String systemPrompt,
    int? compactAt,
  }) {
    _checkRoom(tools.any((t) => t.group == ToolGroup.browser));
    final agent = SubAgent._(
      id: 'a${_agents.length + 1}',
      name: name,
      task: task,
      tools: tools,
      model: model,
      systemPrompt: systemPrompt,
      compactAt: compactAt,
    );
    _agents.add(agent);
    _tell(agent, task);
    unawaited(_work(agent));
    return agent;
  }

  /// Reaches a working agent at its next step; wakes a finished one.
  void send(SubAgent agent, String text) {
    if (agent.isWorking) {
      agent._inbox.add(text);
      return;
    }
    _checkRoom(agent.usesBrowser);
    _news.remove(agent);
    agent
      ..phase = AgentPhase.working
      ..activity = tr('Continuing')
      ..steps = 0
      .._cancel = Completer();
    _tell(agent, text);
    unawaited(_work(agent));
  }

  void stop(SubAgent agent) {
    if (!agent.isWorking) return;
    agent
      ..phase = AgentPhase.stopped
      ..report = 'Stopped before it finished.';
    agent._cancel.complete();
    _changed();
  }

  void stopAll() => working.toList().forEach(stop);

  void _tell(SubAgent a, String text) {
    a.messages.add(_message(a, MessageRole.user, text));
    _changed();
  }

  ChatMessage _message(SubAgent a, MessageRole role, String content,
          {List<ToolCall> toolCalls = const [],
          List<ChatImage> images = const [],
          ToolResultInfo? toolResult,
          String reasoning = '',
          Object? replay}) =>
      ChatMessage(
        id: '${a.id}/${a._nextId++}',
        conversationId: a.id,
        role: role,
        content: content,
        createdAt: DateTime.now(),
        toolCalls: toolCalls,
        images: images,
        toolResult: toolResult,
        reasoning: reasoning,
        replay: replay,
      );

  Future<void> _work(SubAgent a) async {
    // A stopped agent can be woken again while its old run still unwinds.
    final cancel = a._cancel;
    bool over() => cancel.isCompleted || _disposed;
    void finish(AgentPhase phase, String report) {
      if (over()) return;
      a
        ..phase = phase
        ..activity = phase.label
        ..report = report;
      _news.add(a);
      wake();
      _changed();
    }

    try {
      while (!over()) {
        if (a.steps >= _maxSteps) {
          return finish(AgentPhase.failed,
              'Stopped after $_maxSteps steps without a report.');
        }
        final reply = await _ask(a, cancel);
        if (reply == null || over()) return;
        a
          ..messages.add(reply)
          ..steps += 1;
        for (final call in reply.toolCalls) {
          final (output, status) =
              await _host.runAgentTool(a, call, cancel.future);
          if (over()) return;
          a.messages.add(_message(a, MessageRole.tool,
              shorten(output.text, _maxToolText),
              images: output.images,
              toolResult: ToolResultInfo(callId: call.id, status: status)));
          _changed();
        }
        if (a._inbox.isNotEmpty) {
          a._inbox.toList().forEach((t) => _tell(a, t));
          a._inbox.clear();
        } else if (reply.toolCalls.isEmpty) {
          return finish(AgentPhase.done,
              reply.content.isEmpty ? '(no report)' : reply.content);
        }
      }
    } on ProviderException catch (e) {
      finish(AgentPhase.failed, 'The model could not be reached: ${e.message}');
    } catch (e) {
      finish(AgentPhase.failed, 'It broke off: $e');
    }
  }

  /// One reply of the model; null when cancelled. Failures that may pass are
  /// tried again.
  Future<ChatMessage?> _ask(SubAgent a, Completer<void> cancel) async {
    for (var attempt = 0;; attempt++) {
      try {
        await _compact(a, cancel);
        if (cancel.isCompleted) return null;
        a.activity = tr('Thinking');
        _changed();
        return await _reply(a, cancel);
      } on ProviderException catch (e) {
        if (isOverflow(e) &&
            _host.compactLimitOf(a) != null &&
            a._compactor.overflowed(_used(a))) {
          continue;
        }
        if (attempt >= retryDelays.length || !canRetry(e)) rethrow;
      }
      a.activity = tr('No connection to the model, trying again');
      _changed();
      await Future.any([_sleep(retryDelays[attempt]), cancel.future]);
      if (cancel.isCompleted) return null;
    }
  }

  int _overhead(SubAgent a) =>
      overheadTokens(a.systemPrompt, [for (final t in a.tools) t.spec]);
  List<ChatMessage> _history(SubAgent a) =>
      _host.returnsReasoning(a) ? withReasoning(a.messages) : a.messages;

  int _used(SubAgent a) =>
      _overhead(a) +
      contextOf(_history(a), _host.imageLimit)
          .fold(0, (sum, m) => sum + messageTokens(m));

  Future<void> _compact(SubAgent a, Completer<void> cancel) async {
    final summary = await a._compactor.run(
      _history(a),
      conversationId: a.id,
      id: '${a.id}/${a._nextId++}',
      overhead: _overhead(a),
      limit: _host.compactLimitOf(a),
      imageLimit: _host.imageLimit,
      onStart: () {
        a.activity = tr('Compressing the context');
        _changed();
      },
      ask: (system, text) => collectText(
          _host.askModel(a, ChatRequest(
            modelId: a.model,
            systemPrompt: system,
            messages: [_message(a, MessageRole.user, text)],
          )),
          cancel.future),
    );
    if (summary == null || cancel.isCompleted) return;
    for (final (i, m) in a.messages.indexed) {
      // Signed for the conversation as it was.
      if (m.replay != null) a.messages[i] = m.copyWith(replay: () => null);
    }
    a.messages.add(summary);
    _changed();
  }

  Future<ChatMessage?> _reply(SubAgent a, Completer<void> cancel) async {
    final text = StringBuffer();
    final reasoning = StringBuffer();
    final calls = <ToolCall>[];
    Object? replay;
    var truncated = false;
    final done = Completer<void>();
    final sub = _host
        .askModel(a, ChatRequest(
      modelId: a.model,
      messages: pairToolMessages(contextOf(_history(a), _host.imageLimit)
          .where((m) => !m.isEmpty)
          .toList()),
      systemPrompt: a.systemPrompt,
      tools: [for (final t in a.tools) t.spec],
    ))
        .listen((e) {
      switch (e) {
        case TextDelta(text: final t):
          text.write(t);
        case ToolCallEvent(:final call):
          calls.add(call);
        case ReplayEvent(:final data):
          replay = data;
        case TruncatedEvent():
          truncated = true;
        case ReasoningDelta(text: final t):
          reasoning.write(t);
        case AttestationEvent():
          break;
      }
    }, onError: (Object e, StackTrace s) {
      if (!done.isCompleted) done.completeError(e, s);
    }, onDone: () {
      if (!done.isCompleted) done.complete();
    });
    try {
      await Future.any([done.future, cancel.future]);
    } finally {
      done.future.ignore();
      unawaited(sub.cancel());
    }
    if (cancel.isCompleted) return null;
    if (truncated) text.write('\n[cut off: the token limit was reached]');
    return _message(a, MessageRole.assistant, text.toString(),
        toolCalls: calls, reasoning: reasoning.toString(), replay: replay);
  }

  void setActivity(SubAgent a, String text) {
    if (!a.isWorking) return;
    a.activity = text;
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    stopAll();
    _disposed = true;
    super.dispose();
  }
}

/// Pauses between attempts to reach the model during long work.
const retryDelays = [
  Duration(seconds: 3),
  Duration(seconds: 15),
  Duration(seconds: 60),
];

/// A lost connection or a busy server, not a refused request.
bool canRetry(ProviderException e) =>
    e is! ConfidentialException &&
    (e.statusCode == null ||
        e.statusCode == 429 ||
        e.statusCode == 408 ||
        e.statusCode! >= 500);

/// Both ends matter: the start of a file, the end of a log.
String shorten(String text, int max) => text.length <= max
    ? text
    : '${text.substring(0, max ~/ 2)}\n'
        '[... ${text.length - max} characters left out ...]\n'
        '${text.substring(text.length - max ~/ 2)}';
