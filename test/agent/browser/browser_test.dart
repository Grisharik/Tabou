import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/agent/agent_tool.dart';
import 'package:tabou/agent/browser/address.dart';
import 'package:tabou/agent/browser/browser.dart';
import 'package:tabou/agent/browser/browser_tools.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/tools.dart';
import 'package:tabou/state/agent_state.dart';
import 'package:tabou/state/app_state.dart';

import '../../support/fakes.dart';
import 'fake_platform.dart';

void main() {
  late FakeBrowserPlatform platform;
  late BrowserController browser;
  late Map<String, AgentTool> tools;
  late Completer<void> cancel;

  setUp(() {
    platform = FakeBrowserPlatform();
    browser = fakeController(platform);
    tools = {for (final t in browserTools(browser)) t.spec.name: t};
    cancel = Completer<void>();
  });

  Future<ToolOutput> run(String name, [Map<String, Object?> args = const {}]) =>
      tools[name]!.run(
          args, ToolContext(cancelled: cancel.future, onProgress: (_) {}));

  Future<void> pause() => Future<void>.delayed(const Duration(milliseconds: 50));

  test('addresses, searches and refused schemes', () {
    expect(browserAddress('example.com/a b'), startsWith('https://duckduckgo'));
    expect(browserAddress(' example.com '), 'https://example.com');
    expect(browserAddress('сайт.рф/путь'), 'https://сайт.рф/путь');
    expect(browserAddress('localhost:8080/x'), 'http://localhost:8080/x');
    expect(browserAddress('192.168.0.1'), 'http://192.168.0.1');
    expect(browserAddress('http://a.b/?q=1'), 'http://a.b/?q=1');
    expect(browserAddress('что такое 2+2'),
        'https://duckduckgo.com/?q=${Uri.encodeQueryComponent('что такое 2+2')}');
    expect(browserAddress('котики'), contains('duckduckgo.com/?q='));
    expect(browserAddress('a@mail.ru'), contains('duckduckgo.com/?q='));
    expect(browserAddress('about:blank'), 'about:blank');
    for (final bad in [
      'javascript:alert(1)',
      'file:///etc/passwd',
      'data:text/html,x',
      'intent://x',
      'http://',
      '',
    ]) {
      expect(browserAddress(bad), isNull, reason: bad);
    }
    // The shown host is the one the browser will really visit.
    expect(browserHost(browserAddress(r'https://evil.com\@good.com')!),
        'evil.com');
    expect(browserHost('https://good.com@evil.com/'), 'evil.com');
  });

  test('tool set, rules and titles', () {
    expect(tools.values.every((t) => t.group == ToolGroup.browser), isTrue);
    expect({
      for (final t in tools.values)
        if (t.rule != null) t.spec.name: t.rule,
    }, {
      'browser_open': RuleKey.openSite,
      'browser_click': RuleKey.pageAction,
      'browser_type': RuleKey.pageAction,
      'browser_select': RuleKey.pageAction,
      'browser_press': RuleKey.pageAction,
    });
    final open = tools['browser_open']!;
    expect(open.title({'url': 'example.com/path?x=1'}), 'Открыть example.com');
    expect(open.detail({'url': 'example.com/path?x=1'}),
        'https://example.com/path?x=1');
  });

  test('opening returns the page and element names feed the titles', () async {
    final out = await run('browser_open', {'url': 'example.com'});
    expect(out.isError, isFalse);
    expect(out.text, contains('[e1 button "Войти"]'));
    expect(platform.agentCommands.single['limit'], 6000);
    expect(tools['browser_click']!.title({'ref': 'e1'}), 'Нажать «Войти»');
    expect(tools['browser_click']!.detail({'ref': 'e1'}),
        'Нажать «Войти»\nСтраница: https://example.com');
    expect(browser.controlledByModel, isTrue);

    final typed = 'a"b\'c\n</script>\\${String.fromCharCode(0x2028)}';
    await run('browser_type', {'ref': 'e2', 'text': typed});
    final sent = platform.agentCommands.firstWhere((c) => c['op'] == 'type');
    expect(sent['text'], typed);
    expect(sent['name'], 'Почта');
    expect(sent['nextRef'], 3);
  });

  test('agent refusals and missing pages are errors', () async {
    expect((await run('browser_snapshot')).text, contains('No page is open'));
    await run('browser_open', {'url': 'example.com'});
    platform.answers['click'] = (_) => {'ok': false, 'error': 'Ref e9 is stale'};
    final out = await run('browser_click', {'ref': 'e9'});
    expect(out.isError, isTrue);
    expect(out.text, 'Ref e9 is stale');
    expect((await run('browser_click')).isError, isTrue);
    expect((await run('browser_open', {'url': 'file:///x'})).isError, isTrue);
  });

  test('dialogs and notices reach the model once', () async {
    await run('browser_open', {'url': 'example.com'});
    platform.emit('dialog', {'type': 'confirm', 'message': 'Удалить?'});
    final out = await run('browser_snapshot');
    expect(out.text, contains('confirm dialog, answered by dismissing it'));
    expect((await run('browser_snapshot')).text, isNot(contains('dialog')));
  });

  test('screenshot returns the picture', () async {
    await run('browser_open', {'url': 'example.com'});
    final out = await run('browser_screenshot');
    expect(out.images.single.height, 1480);
    expect(platform.calls.lastWhere((c) => c.$1 == 'screenshot').$2,
        {'maxSide': 1568});
  });

  test('one element is looked at up close', () async {
    await run('browser_open', {'url': 'example.com'});
    platform.answers['look'] = (_) => {
          'rect': [0, .25, 1, .5]
        };
    final out = await run('browser_screenshot', {'ref': 'e1'});
    expect((out.isError, out.images.length), (false, 1), reason: out.text);
    expect(platform.calls.lastWhere((c) => c.$1 == 'screenshot').$2, {
      'maxSide': 1568,
      'rect': [0.0, .25, 1.0, .5]
    });
  });

  test('a take over makes calls wait and skips actions on old refs', () async {
    await run('browser_open', {'url': 'example.com'});
    browser.takeOver();
    expect(platform.calls.last.$1, 'setModelControl');
    expect(platform.calls.last.$2, {'model': false});

    var done = false;
    final click = run('browser_click', {'ref': 'e1'})
      ..then((_) => done = true);
    await pause();
    expect(done, isFalse);
    expect(platform.agentCommands.where((c) => c['op'] == 'click'), isEmpty);

    browser.giveBack();
    final out = await click;
    expect(out.text, contains('the user had control'));
    expect(out.text, contains('Not done'));
    expect(platform.agentCommands.where((c) => c['op'] == 'click'), isEmpty);

    // Having seen the new page, the model may act.
    final again = await run('browser_click', {'ref': 'e1'});
    expect(again.text, contains('Done click.'));
    expect(again.text, isNot(contains('the user had control')));
  });

  test('a take over during a call holds its result back', () async {
    await run('browser_open', {'url': 'example.com'});
    final click = run('browser_click', {'ref': 'e1'});
    var done = false;
    click.then((_) => done = true);
    await pause();
    browser.takeOver();
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(done, isFalse);
    browser.giveBack();
    final out = await click;
    expect(out.text, contains('the user had control'));
    expect(out.text, contains('Done click.'));
  });

  test('stopping ends a waiting call and frees the browser', () async {
    await run('browser_open', {'url': 'example.com'});
    browser.takeOver();
    final click = run('browser_click', {'ref': 'e1'});
    await pause();
    cancel.complete();
    expect((await click).text, contains('Stopped'));
    expect(browser.control, BrowserControl.free);
  });

  test('ask_user waits until control is handed back', () async {
    await run('browser_open', {'url': 'example.com'});
    var done = false;
    final ask = run('browser_ask_user', {'reason': 'Войдите в аккаунт'})
      ..then((_) => done = true);
    await pause();
    expect(browser.userRequest, 'Войдите в аккаунт');
    expect(done, isFalse);
    browser.takeOver();
    await pause();
    expect(done, isFalse);
    browser.giveBack();
    final out = await ask;
    expect(out.text, contains('handed control back'));
    expect(out.text, contains('the user had control'));
    expect(browser.userRequest, isNull);
  });

  test('runEnded gives the browser back to the user', () async {
    await run('browser_open', {'url': 'example.com'});
    browser.runEnded();
    expect(browser.control, BrowserControl.free);
    expect(platform.calls.last.$2, {'model': false});
  });

  test('old data is erased before the first page unless kept', () async {
    for (final keep in [false, true]) {
      final p = FakeBrowserPlatform();
      final b = fakeController(p, keepData: () async => keep);
      await b.open('https://a.example');
      await b.open('https://b.example');
      expect(p.methods, [if (!keep) 'clearData', 'open', 'open']);
    }
  });

  test('locking erases the browser, or only closes tabs when data is kept',
      () async {
    for (final keep in [false, true]) {
      final p = FakeBrowserPlatform();
      final vault = FakeVault(passphrase: 'p', status: VaultStatus.unlocked);
      await vault.repo
          .saveAgentSettings(AgentSettings(keepBrowserData: keep));
      final container = ProviderContainer(overrides: [
        vaultProvider.overrideWithValue(vault),
        browserPlatformProvider.overrideWith((_, _) => p),
      ]);
      final b = container.read(browserProvider('c'));
      await container.read(agentSettingsProvider.future);
      await b.open('https://a.example');
      p.calls.clear();
      await container.read(vaultStatusProvider.notifier).lock();
      await pause();
      expect(p.methods, contains(keep ? 'closeAll' : 'clearData'));
      expect(p.methods, isNot(contains(keep ? 'clearData' : 'closeAll')));
      expect(b.tabs, isEmpty);
      container.dispose();
    }
  });

  test('every chat has its own browser, sharing only the site data', () async {
    final platforms = <String, FakeBrowserPlatform>{};
    final container = ProviderContainer(overrides: [
      vaultProvider.overrideWithValue(FakeVault()),
      browserPlatformProvider
          .overrideWith((_, id) => platforms[id] = FakeBrowserPlatform()),
    ]);
    addTearDown(container.dispose);
    BrowserController of(String id) => container.read(browserProvider(id));
    await of('a').open('https://a.example');
    await of('b').open('https://b.example');
    expect(of('a').activeTab!.url, 'https://a.example');
    expect(of('b').activeTab!.url, 'https://b.example');
    // Opening the second must not sign the first out.
    expect(platforms['a']!.methods, contains('clearData'));
    expect(platforms['b']!.methods, isNot(contains('clearData')));

    of('a').beginCall();
    expect(of('a').controlledByModel, isTrue);
    expect(of('b').control, BrowserControl.free);

    // Idle pages make room, those in use stay.
    for (final id in ['c', 'd', 'e']) {
      await of(id).open('https://$id.example');
    }
    expect(of('a').tabs, hasLength(1));
    expect(of('b').tabs, isEmpty);
    expect(of('c').tabs, hasLength(1));

    await container.read(conversationsProvider.notifier).delete('c');
    expect(platforms['c']!.disposed, isTrue);
    expect(platforms['a']!.disposed, isFalse);
  });

  test('events of the channel go to the browser they name', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final got = <String>[];
    final a = ChannelBrowserPlatform('a')..listen((e, d) => got.add('a $e $d'));
    ChannelBrowserPlatform('b').listen((e, d) => got.add('b $e $d'));
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    const channel = MethodChannel('tabou/browser');
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    Future<void> emit(String browser) => messenger.handlePlatformMessage(
        'tabou/browser',
        const StandardMethodCodec().encodeMethodCall(
            MethodCall('notice', {'browser': browser, 'data': 1})),
        (_) {});
    await emit('a');
    await emit('b');
    a.dispose();
    await emit('a');
    expect(got, ['a notice 1', 'b notice 1']);
    expect(calls.single.method, 'dispose');
    expect(calls.single.arguments, {'browser': 'a'});
  });

  test('other platforms answer that there is no browser', () async {
    platform.isAvailable = false;
    final out = await run('browser_open', {'url': 'example.com'});
    expect(out.isError, isTrue);
    expect(out.text, contains('not available'));
    expect(platform.calls, isEmpty);
  });
}
