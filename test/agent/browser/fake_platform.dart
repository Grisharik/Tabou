import 'dart:convert';
import 'dart:typed_data';

import 'package:tabou/agent/browser/browser.dart';

/// Stands in for the Kotlin side: tabs with history and a scripted page agent.
class FakeBrowserPlatform implements BrowserPlatform {
  FakeBrowserPlatform({this.isAvailable = true});
  @override
  bool isAvailable;
  final calls = <(String, Map<String, Object?>?)>[];

  /// The commands the page agent received.
  final agentCommands = <Map<String, Object?>>[];

  /// Answers for agent operations, by op.
  final answers = <String, Map<String, Object?> Function(Map<String, Object?>)>{};

  final tabs = <Map<String, Object?>>[];
  final _history = <int, List<String>>{};
  int? active;
  var _next = 1;
  void Function(String, Object?)? _listener;

  List<String> get methods => [for (final c in calls) c.$1];

  @override
  void listen(void Function(String event, Object? data) onEvent) =>
      _listener = onEvent;

  void emit(String event, Object? data) => _listener!(event, data);
  void push() => emit('state', state());

  Map<String, Object?> state() => {
        'active': active,
        'tabs': [
          for (final t in tabs)
            {...t, 'canGoBack': _history[t['id']]!.length > 1},
        ],
      };

  Map<String, Object?> get _current => tabs.firstWhere((t) => t['id'] == active);

  bool disposed = false;
  @override
  void dispose() => disposed = true;

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? args]) async {
    calls.add((method, args));
    switch (method) {
      case 'open':
        final url = args!['url']! as String;
        if (active == null || args['newTab'] == true) {
          active = _next++;
          tabs.add({'id': active});
          _history[active!] = [];
        }
        _history[active]!.add(url);
        _current.addAll(
            {'url': url, 'title': url == 'about:blank' ? '' : 'Сайт'});
      case 'back':
        final h = _history[active]!..removeLast();
        _current['url'] = h.last;
      case 'switch':
        active = args!['id']! as int;
      case 'close':
        tabs.removeWhere((t) => t['id'] == args!['id']);
        if (active == args!['id']) {
          active = tabs.isEmpty ? null : tabs.last['id']! as int;
        }
      case 'closeAll' || 'clearData':
        tabs.clear();
        active = null;
      case 'eval':
        final script = args!['script']! as String;
        final command = (jsonDecode(
                script.substring('AGENT('.length, script.length - 1)) as Map)
            .cast<String, Object?>();
        agentCommands.add(command);
        final op = command['op']! as String;
        final answer = answers[op]?.call(command) ??
            (op == 'snapshot'
                ? {
                    'text': 'Page: Сайт\n[e1 button "Войти"]',
                    'names': {'e1': 'Войти', 'e2': 'Почта'},
                    'nextRef': 3,
                  }
                : {'text': 'Done $op.'});
        return jsonEncode(jsonEncode({'ok': true, ...answer}));
      case 'screenshot':
        return {
          'bytes': Uint8List.fromList([1, 2, 3]),
          'width': 720,
          'height': 1480,
        };
    }
    return state();
  }
}

BrowserController fakeController(FakeBrowserPlatform p,
        {Future<bool> Function()? keepData, BrowserProfile? profile}) =>
    BrowserController(p,
        script: () async => 'AGENT',
        profile: profile ?? BrowserProfile(keepData: keepData),
        idleAfter: null);
