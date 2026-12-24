import '../../core/tools.dart';
import '../../l10n/l10n.dart';
import '../agent_tool.dart';
import 'address.dart';
import 'browser.dart';

/// Length of the snapshot that follows an action.
const _short = 6000;

const _noPage = 'No page is open. Use browser_open first.';

List<AgentTool> browserTools(BrowserController b) {
  String? name(Object? ref) {
    final n = b.element(ref)?.name ?? '';
    return n.isEmpty ? null : '«$n»';
  }

  String element(Object? ref) => name(ref) ?? tr('element {0}', [ref]);

  String onPage(Object? ref, String what) {
    final url = b.element(ref)?.url ?? '';
    return url.isEmpty ? what : tr('{0}\nPage: {1}', [what, url]);
  }

  _Tool tool(
    String toolName,
    String description, {
    required Map<String, Object?> properties,
    List<String> required = const [],
    RuleKey? rule,
    required String Function(Map<String, Object?>) title,
    String Function(Map<String, Object?>)? detail,
    required Future<ToolOutput> Function(Map<String, Object?>, _Call) body,
    bool gated = true,
  }) =>
      _Tool(
        b,
        ToolSpec(name: toolName, description: description, schema: {
          'type': 'object',
          'properties': properties,
          'required': required,
        }),
        rule,
        title,
        detail ?? title,
        body,
        gated,
      );

  const text = {'type': 'string'};
  const ref = {'type': 'string', 'description': 'Element ref, such as e12'};

  /// An action on what the model saw: not done if the user was there meanwhile.
  Future<ToolOutput> act(
      _Call call, String op, Map<String, Object?> args) async {
    if (b.userHadControl) {
      return call.report('Not done: the page may have changed. Check the '
          'snapshot and repeat if it still makes sense.');
    }
    final shown = b.element(args['ref']);
    final result = await b.agent(
        op, {...args, if (shown != null) 'name': shown.name});
    await b.settle(call.stopped);
    return call.report(result['text']! as String);
  }

  String refOf(Map<String, Object?> args) => _string(args, 'ref');

  return [
    tool(
      'browser_open',
      'Open a web address in the browser (http or https; plain words are '
          'searched). Returns the page snapshot.',
      properties: {
        'url': text,
        'new_tab': {'type': 'boolean'},
      },
      required: ['url'],
      rule: RuleKey.openSite,
      title: (a) {
        final url = browserAddress('${a['url']}');
        return tr('Open {0}', [url == null ? a['url'] : browserHost(url)]);
      },
      detail: (a) => browserAddress('${a['url']}') ?? '${a['url']}',
      body: (a, call) async {
        final url = browserAddress(_string(a, 'url'));
        if (url == null) {
          return const ToolOutput.error(
              'Only http and https addresses can be opened.');
        }
        await b.load(url, newTab: a['new_tab'] == true);
        await b.settle(call.stopped);
        return call.report('Opened.');
      },
    ),
    tool(
      'browser_tabs',
      'List the tabs, switch to or close one, or go back, forward or reload in '
          'the current one.',
      properties: {
        'action': {
          'type': 'string',
          'enum': ['list', 'switch', 'close', 'back', 'forward', 'reload'],
        },
        'tab': {'type': 'integer', 'description': 'Tab number from the list'},
      },
      required: ['action'],
      title: (a) => switch (a['action']) {
        'switch' => tr('Switch to tab {0}', [a['tab']]),
        'close' => tr('Close tab {0}', [a['tab'] ?? '']).trim(),
        'back' => tr('Go back'),
        'forward' => tr('Go forward'),
        'reload' => tr('Reload the page'),
        _ => tr('List of tabs'),
      },
      body: (a, call) async {
        final action = _string(a, 'action');
        if (action == 'list') {
          if (b.tabs.isEmpty) return const ToolOutput(_noPage);
          return ToolOutput([
            for (final (i, t) in b.tabs.indexed)
              '${i + 1}${t == b.activeTab ? ' (current)' : ''}: '
                  '${_oneLine(t.title)} ${t.url}',
          ].join('\n'));
        }
        if (b.tabs.isEmpty) return const ToolOutput.error(_noPage);
        BrowserTab? picked;
        if (a['tab'] case final num n) {
          if (n < 1 || n > b.tabs.length) {
            return const ToolOutput.error('There is no such tab.');
          }
          picked = b.tabs[n.toInt() - 1];
        }
        switch (action) {
          case 'switch':
            if (picked == null) return const ToolOutput.error('Which tab?');
            await b.command('switch', {'id': picked.id});
          case 'close':
            await b.command('close', {'id': (picked ?? b.activeTab!).id});
            if (b.tabs.isEmpty) return const ToolOutput('Closed the last tab.');
          case 'back' || 'forward' || 'reload':
            final tab = b.activeTab!;
            if (action == 'back' && !tab.canGoBack ||
                action == 'forward' && !tab.canGoForward) {
              return ToolOutput.error('There is nothing to go $action to.');
            }
            await b.command(action);
          default:
            return const ToolOutput.error('Unknown action.');
        }
        await b.settle(call.stopped);
        return call.report('Done.');
      },
    ),
    tool(
      'browser_snapshot',
      'Read the current page as text with refs for its elements. Refs from '
          'earlier snapshots stop working. Use offset to read on.',
      properties: {
        'offset': {'type': 'integer'},
      },
      title: (_) => tr('Look at the page'),
      body: (a, call) async {
        if (b.activeTab == null) return const ToolOutput.error(_noPage);
        return call.report(null,
            offset: (a['offset'] as num?)?.toInt() ?? 0, limit: 20000);
      },
    ),
    tool(
      'browser_find',
      'Find text on the current page. Returns matching lines with fresh refs.',
      properties: {'text': text},
      required: ['text'],
      title: (a) => tr('Find “{0}” on the page', [_oneLine('${a['text']}')]),
      body: (a, call) async {
        if (b.activeTab == null) return const ToolOutput.error(_noPage);
        final r = await b.agent('find', {'text': _string(a, 'text')});
        return call.report(r['text']! as String, snapshot: false);
      },
    ),
    tool(
      'browser_screenshot',
      'Look at the visible part of the page as a picture. With ref, look at '
          'one element up close, such as an image or a chart; it is scrolled '
          'into view.',
      properties: const {'ref': ref},
      title: (a) => a['ref'] == null
          ? tr('Screenshot of the page')
          : tr('Look closely at {0}', [element(a['ref'])]),
      body: (a, call) async {
        if (b.activeTab == null) return const ToolOutput.error(_noPage);
        List<double>? rect;
        if (a['ref'] != null) {
          final args = {'ref': refOf(a)};
          await b.agent('look', args);
          // Pictures often load only once they come into view.
          await b.settle(call.stopped);
          rect = [
            for (final v in (await b.agent('look', args))['rect']! as List)
              (v as num).toDouble(),
          ];
          await call.gate();
        }
        final image = await b.screenshot(rect);
        final out = await call.report(
            rect == null
                ? 'Screenshot of the visible part of the page.'
                : 'Picture of element ${a['ref']}, as far as it fits the '
                    'screen.',
            snapshot: false);
        return ToolOutput(out.text, images: [image]);
      },
    ),
    tool(
      'browser_click',
      'Click an element.',
      properties: {'ref': ref},
      required: ['ref'],
      rule: RuleKey.pageAction,
      title: (a) => tr('Tap {0}', [element(a['ref'])]),
      detail: (a) => onPage(a['ref'], tr('Tap {0}', [element(a['ref'])])),
      body: (a, call) => act(call, 'click', {'ref': refOf(a)}),
    ),
    tool(
      'browser_type',
      'Replace the text of a field. submit presses Enter afterwards. Password '
          'fields are refused: ask the user to sign in.',
      properties: {
        'ref': ref,
        'text': text,
        'submit': {'type': 'boolean'},
      },
      required: ['ref', 'text'],
      rule: RuleKey.pageAction,
      title: (a) => tr('Type text into {0}',
          [name(a['ref']) ?? tr('field {0}',
          [a['ref']])]),
      detail: (a) => onPage(
          a['ref'],
          tr('Type into {0}{1}:\n{2}',
              [element(a['ref']), a['submit'] == true ? tr(' and submit') : '', a['text']])),
      body: (a, call) => act(call, 'type', {
        'ref': refOf(a),
        'text': _string(a, 'text'),
        'submit': a['submit'] == true,
      }),
    ),
    tool(
      'browser_select',
      'Choose an option of a select element by its label or value.',
      properties: {'ref': ref, 'value': text},
      required: ['ref', 'value'],
      rule: RuleKey.pageAction,
      title: (a) => tr('Choose “{0}”', [_oneLine('${a['value']}')]),
      detail: (a) => onPage(a['ref'],
          tr('Choose “{0}” in the list {1}', [a['value'], element(a['ref'])])),
      body: (a, call) => act(
          call, 'select', {'ref': refOf(a), 'value': _string(a, 'value')}),
    ),
    tool(
      'browser_press',
      'Press a key in the focused element: Enter, Tab, Escape, Backspace, '
          'Space, arrows, PageUp, PageDown, Home, End or one character.',
      properties: {'key': text},
      required: ['key'],
      rule: RuleKey.pageAction,
      title: (a) => tr('Press the key {0}', [_oneLine('${a['key']}')]),
      detail: (a) {
        final url = b.activeTab?.url ?? '';
        return tr('Press the key {0}{1}',
            [a['key'], url.isEmpty ? '' : tr('\nPage: {0}', [url])]);
      },
      body: (a, call) =>
          act(call, 'press', {'keyName': _string(a, 'key')}),
    ),
    tool(
      'browser_scroll',
      'Scroll the page up, down, left, right, to the top or bottom, or bring '
          'the element with ref into view.',
      properties: {
        'direction': {
          'type': 'string',
          'enum': ['up', 'down', 'left', 'right', 'top', 'bottom'],
        },
        'ref': ref,
      },
      title: (a) => switch (a['direction']) {
        'up' => tr('Scroll up'),
        'down' => tr('Scroll down'),
        'left' => tr('Scroll left'),
        'right' => tr('Scroll right'),
        'top' => tr('Scroll to the top'),
        'bottom' => tr('Scroll to the bottom'),
        _ => tr('Scroll to {0}', [element(a['ref'])]),
      },
      body: (a, call) => act(call, 'scroll', {
        'direction': ?a['direction'],
        'ref': ?a['ref'],
      }),
    ),
    tool(
      'browser_wait',
      'Wait for ms milliseconds (at most 10000), or until text appears on the '
          'page.',
      properties: {
        'ms': {'type': 'integer'},
        'text': text,
      },
      title: (a) => a['text'] == null
          ? tr('Wait')
          : tr('Wait for “{0}”', [_oneLine('${a['text']}')]),
      body: (a, call) async {
        if (b.activeTab == null) return const ToolOutput.error(_noPage);
        final wanted = a['text'] as String?;
        final ms = ((a['ms'] as num?)?.toInt() ?? (wanted == null ? 1000 : 10000))
            .clamp(0, 10000);
        var found = false;
        for (var passed = 0; passed < ms && !call.stopped(); passed += 250) {
          if (wanted != null && passed % 500 == 0) {
            found = (await b.agent('hasText', {'text': wanted}))['found'] == true;
            if (found) break;
          }
          await Future<void>.delayed(
              Duration(milliseconds: (ms - passed).clamp(0, 250)));
        }
        return call.report(wanted == null
            ? 'Waited $ms ms.'
            : found
                ? 'The text appeared.'
                : 'The text did not appear in $ms ms.');
      },
    ),
    tool(
      'browser_ask_user',
      'Ask the user to take over the browser, for example to sign in or solve a '
          'captcha, and wait until they hand it back.',
      properties: {
        'reason': {
          'type': 'string',
          'description': 'What the user should do, in the user\'s language',
        },
      },
      required: ['reason'],
      // It waits for the user itself, also when they already have the page.
      gated: false,
      title: (_) => tr('Your help is needed in the browser'),
      detail: (a) => '${a['reason']}',
      body: (a, call) async {
        final reason = _string(a, 'reason');
        if (b.activeTab == null) return const ToolOutput.error(_noPage);
        call.context.onProgress(tr('Open the browser and tap “Take control”'));
        await b.requestUser(reason, call.context.cancelled);
        return call.report('The user handed control back.');
      },
    ),
  ];
}

String _oneLine(String s) {
  final line = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return line.length > 60 ? '${line.substring(0, 60)}…' : line;
}

String _string(Map<String, Object?> args, String key) {
  final v = args[key];
  if (v is String) return v;
  throw BrowserFailure('The argument "$key" must be a string.');
}

/// One running tool call.
class _Call {
  _Call(this.b, this.context);
  final BrowserController b;
  final ToolContext context;
  var _stopped = false;
  bool stopped() => _stopped;

  /// Waits while the user holds the browser.
  Future<void> gate() async {
    if (b.control == BrowserControl.user) {
      context.onProgress(tr('You are controlling the browser'));
    }
    await b.whenReleased(context.cancelled);
    // Lets the cancel listener run before anything is done.
    await null;
    if (_stopped) throw const BrowserFailure('Stopped by the user.');
  }

  /// [outcome], what happened meanwhile, and the page as it is now.
  Future<ToolOutput> report(String? outcome,
      {bool snapshot = true, int offset = 0, int limit = _short}) async {
    await gate();
    final tab = b.activeTab;
    String? page;
    if (snapshot && tab != null) {
      try {
        page = (await b.agent('snapshot', {'offset': offset, 'limit': limit}))[
            'text']! as String;
      } on BrowserFailure catch (e) {
        page = 'URL: ${tab.url}\nThe page cannot be read: ${e.message}';
      }
    }
    return ToolOutput([
      if (b.takeUserHadControl())
        'Note: the user had control of the browser; the page may have changed.',
      ?outcome,
      ...b.takeReports(),
      if (b.tabs.length > 1)
        'Tab ${b.tabs.indexOf(b.activeTab!) + 1} of ${b.tabs.length}.',
      if (tab?.error case final error?) 'The page did not load: $error',
      if (tab?.loading == true) 'The page is still loading.',
      ?page,
    ].join('\n'));
  }
}

class _Tool implements AgentTool {
  _Tool(this.browser, this.spec, this.rule, this._title, this._detail,
      this._body, this._gated);
  final bool _gated;
  final BrowserController browser;
  final String Function(Map<String, Object?>) _title, _detail;
  final Future<ToolOutput> Function(Map<String, Object?>, _Call) _body;

  @override
  final ToolSpec spec;
  @override
  final RuleKey? rule;
  @override
  ToolGroup get group => ToolGroup.browser;
  @override
  String title(Map<String, Object?> args) => _title(args);
  @override
  String detail(Map<String, Object?> args) => _detail(args);

  @override
  Future<ToolOutput> run(
      Map<String, Object?> args, ToolContext context) async {
    if (!browser.isAvailable) {
      return const ToolOutput.error(
          'The browser is not available on this platform.');
    }
    final call = _Call(browser, context);
    context.cancelled.then((_) {
      call._stopped = true;
      browser.runEnded();
    });
    browser.beginCall();
    try {
      if (_gated) await call.gate();
      return await _body(args, call);
    } on BrowserFailure catch (e) {
      return ToolOutput.error([...browser.takeReports(), e.message].join('\n'));
    } finally {
      browser.endCall();
    }
  }
}
