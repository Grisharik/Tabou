import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/agent/agent_providers.dart';
import 'package:tabou/agent/agent_tool.dart';
import 'package:tabou/agent/mcp/mcp_hub.dart';
import 'package:tabou/agent/mcp/mcp_tools.dart';
import 'package:tabou/agent/sandbox/sandbox.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/tools.dart';
import 'package:tabou/state/agent_state.dart';
import 'package:tabou/state/app_state.dart';

import '../../support/fake_sandbox.dart';
import '../../support/fakes.dart';

/// A small stdio server. argv: era (modern|legacy), mode, log file.
const _server = r'''
import base64, json, os, sys, time
era, mode, log = sys.argv[1], sys.argv[2], sys.argv[3]
def note(line):
    with open(log, 'a') as f: f.write(line + '\n')
def send(m):
    sys.stdout.write(json.dumps(dict(jsonrpc='2.0', **m)) + '\n')
    sys.stdout.flush()
def ok(i, r):
    if era == 'modern': r = dict(resultType='complete', **r)
    send(dict(id=i, result=r))
def err(i, code, msg, data=None):
    send(dict(id=i, error=dict(code=code, message=msg, data=data)))

note('start %d' % os.getpid())
print('not json at all', flush=True)
sys.stderr.write('\x1b[31mserver booting\x1b[0m\n'); sys.stderr.flush()
if mode == 'crash':
    sys.stderr.write('boom: missing token\n'); sys.exit(2)
initialized = False
if mode == 'slowstart': time.sleep(1.0)
def schema(**p): return dict(type='object', properties=p)
TOOLS = [
    dict(name='echo', description='Echoes text.\nSecond line.',
         inputSchema=schema(text=dict(type='string'))),
    dict(name='mixed', description='All content types.', inputSchema=schema()),
    dict(name='fail', description='Fails.', inputSchema=schema()),
    dict(name='slow', description='Sleeps.', inputSchema=schema()),
    dict(name='die', description='Exits.', inputSchema=schema()),
    dict(name='ask', description='Needs input.', inputSchema=schema()),
    dict(name='env', description='Reads GREETING.', inputSchema=schema()),
]
for line in sys.stdin:
    m = json.loads(line)
    i, method, params = m.get('id'), m.get('method'), m.get('params') or {}
    note('in ' + line.strip())
    if method is None: continue
    meta = params.get('_meta') or {}
    if era == 'modern':
        if i is None: continue
        if (meta.get('io.modelcontextprotocol/protocolVersion') != '2026-07-28'
                or 'io.modelcontextprotocol/clientCapabilities' not in meta):
            err(i, -32602, 'missing _meta'); continue
        if method == 'initialize':
            err(i, -32601, 'modern only'); continue
        if method == 'server/discover':
            if mode == 'future':
                err(i, -32022, 'Unsupported protocol version',
                    dict(supported=['2030-01-01'])); continue
            ok(i, dict(supportedVersions=['2026-07-28'],
                       capabilities=dict(tools={}))); continue
    else:
        if method == 'server/discover':
            if mode == 'silent': continue
            if mode == 'dies': sys.exit(1)
            err(i, -32601, 'Method not found'); continue
        if method == 'initialize':
            ok(i, dict(protocolVersion='2025-11-25',
                       capabilities=dict(tools={}),
                       serverInfo=dict(name='t', version='1')))
            continue
        if method == 'notifications/initialized':
            initialized = True
            send(dict(id='s1', method='ping'))
            send(dict(id='s2', method='roots/list'))
            continue
        if i is None: continue
        if not initialized:
            err(i, -32002, 'not initialized'); continue
    if method == 'tools/list':
        if params.get('cursor') == 'p2': ok(i, dict(tools=TOOLS[2:]))
        else: ok(i, dict(tools=TOOLS[:2], nextCursor='p2'))
        continue
    if method != 'tools/call':
        err(i, -32601, 'Method not found'); continue
    name, args = params['name'], params.get('arguments') or {}
    text = lambda t: dict(type='text', text=t)
    if name == 'echo': ok(i, dict(content=[text(args.get('text', ''))]))
    elif name == 'env': ok(i, dict(content=[text(os.environ.get('GREETING', ''))]))
    elif name == 'fail': ok(i, dict(content=[text('bad date')], isError=True))
    elif name == 'mixed':
        ok(i, dict(content=[
            dict(type='image', mimeType='image/png', data='iVBORw0KGgo='),
            dict(type='image', mimeType='image/jpeg', data=base64.b64encode(bytes(
                [255,216,255,192,0,11,8,0,2,0,3,1,1,17,0,255,218,0,8,1,1,0,0,63,0,1,255,217]
            )).decode()),
            dict(type='resource_link', uri='file:///a', name='a'),
            dict(type='resource', resource=dict(uri='file:///b', text='inside')),
        ], structuredContent=dict(n=5)))
    elif name == 'ask': send(dict(id=i, result=dict(resultType='input_required')))
    elif name == 'die':
        sys.stderr.write('fatal: out of cheese\n'); sys.stderr.flush(); os._exit(7)
    elif name == 'slow': pass
    else: err(i, -32602, 'Unknown tool: ' + name)
note('eof')
''';

const _fast = McpTimeouts(
  probe: Duration(milliseconds: 400),
  start: Duration(seconds: 10),
  list: Duration(seconds: 5),
  call: Duration(seconds: 2),
);

void main() {
  late FakeSandbox sandbox;
  late Directory dir;
  late AgentSettings settings;
  late McpHub hub;
  late Map<String, AgentTool> tools;

  setUp(() {
    sandbox = FakeSandbox();
    dir = Directory.systemTemp.createTempSync('mcp');
    File('${dir.path}/server.py').writeAsStringSync(_server);
    settings = const AgentSettings();
    hub = McpHub(sandbox,
        settings: () async => settings,
        change: (f) async => settings = f(settings),
        timeouts: _fast);
    tools = {for (final t in mcpTools(hub)) t.spec.name: t};
  });
  tearDown(() async {
    hub.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await sandbox.disconnect();
    dir.deleteSync(recursive: true);
  });

  String log() => File('${dir.path}/log').readAsStringSync();
  String command(String era, [String mode = 'ok']) =>
      'python3 -u ${dir.path}/server.py $era $mode ${dir.path}/log';

  Future<ToolOutput> run(String name, Map<String, Object?> args,
          {Future<void>? cancelled}) =>
      tools[name]!.run(
          args,
          ToolContext(
              cancelled: cancelled ?? Completer<void>().future,
              onProgress: (_) {}));

  Future<ToolOutput> call(String tool, [Map<String, Object?>? args]) =>
      run('mcp_call', {'server': 's', 'tool': tool, 'arguments': ?args});

  Future<ToolOutput> add(String era,
          [String mode = 'ok', Map<String, Object?>? env]) =>
      run('mcp_add',
          {'name': 's', 'command': command(era, mode), 'env': ?env});

  Iterable<Map<String, Object?>> sent() => [
        for (final line in log().split('\n'))
          if (line.startsWith('in '))
            jsonDecode(line.substring(3)) as Map<String, Object?>,
      ];

  Future<void> allExit() async {
    for (final p in sandbox.processes) {
      await p.exitCode.timeout(const Duration(seconds: 5));
    }
  }

  test('tools have the agreed rules and the group', () {
    expect({for (final t in tools.values) t.spec.name: t.rule}, {
      'mcp_servers': null,
      'mcp_add': RuleKey.mcpSetup,
      'mcp_remove': RuleKey.mcpSetup,
      'mcp_tools': null,
      'mcp_call': RuleKey.mcpCall,
    });
    expect(tools.values.every((t) => t.group == ToolGroup.sandbox), isTrue);
    for (final t in tools.values) {
      t.title({});
      t.detail({'env': 'x', 'arguments': 'y'});
    }
    expect(
        tools['mcp_add']!.detail({
          'command': 'npx x',
          'env': {'A': '1'}
        }),
        'npx x\nA=1');
  });

  for (final era in ['modern', 'legacy']) {
    test('$era: add, list, call every content type', () async {
      final added = await add(era, 'ok', {'GREETING': 'привет'});
      expect(added.isError, isFalse, reason: added.text);
      expect(added.text, contains('- echo: Echoes text.'));
      expect(added.text, contains('- env:'), reason: 'both pages');
      expect(settings.mcpServers.single.env, {'GREETING': 'привет'});

      expect((await call('echo', {'text': 'héllo\nworld'})).text,
          'héllo\nworld');
      expect((await call('env')).text, 'привет');
      final failed = await call('fail');
      expect((failed.isError, failed.text), (true, 'bad date'));
      final mixed = await call('mixed');
      expect(mixed.images.single.width, 3);
      expect(mixed.text, contains('image/png image that cannot be shown'));
      expect(mixed.text, contains('[resource: a file:///a]'));
      expect(mixed.text, contains('inside'));
      final unknown = await call('nope');
      expect(unknown.text, contains('-32602'));

      final described = await run('mcp_tools', {'server': 's'});
      expect(described.text, contains('## echo\nEchoes text.\nSecond line.'));
      expect(described.text, contains('"text":{"type":"string"}'));
      final list = await run('mcp_servers', {});
      expect(list.text, startsWith('s: connected; tools: echo, mixed,'));
      expect(sandbox.processes, hasLength(1));

      final requests = sent().where((m) => m['method'] != null).toList();
      if (era == 'modern') {
        expect(requests.first['method'], 'server/discover');
        expect(requests.any((m) => m['method'] == 'initialize'), isFalse);
        for (final m in requests) {
          expect((m['params'] as Map)['_meta'], isNotNull);
        }
      } else {
        expect(requests.map((m) => m['method']).take(3),
            ['server/discover', 'initialize', 'notifications/initialized']);
        expect(
            sent().where((m) => m['id'] == 's1').single['result'], isEmpty);
        expect(
            (sent().where((m) => m['id'] == 's2').single['error']
                as Map)['code'],
            -32601);
      }

      final removed = await run('mcp_remove', {'name': 's'});
      expect(removed.isError, isFalse);
      expect(settings.mcpServers, isEmpty);
      await allExit();
      expect(log(), contains('eof'), reason: 'closed through stdin');
    });
  }

  test('a legacy server silent on the probe', () async {
    expect((await add('legacy', 'silent')).isError, isFalse);
    expect((await call('echo', {'text': 'a'})).text, 'a');
    expect(sandbox.processes, hasLength(1));
  });

  test('a slow modern server is still taken as modern', () async {
    final r = await add('modern', 'slowstart');
    expect(r.isError, isFalse, reason: r.text);
    expect((await call('echo', {'text': 'a'})).text, 'a');
    expect(
        (sent().last['params'] as Map)['_meta'], isNotNull);
  });

  test('a server that dies on the probe is restarted', () async {
    final r = await add('legacy', 'dies');
    expect(r.isError, isFalse, reason: r.text);
    expect(sandbox.processes, hasLength(2));
  });

  test('a failed start reports stderr and is not saved', () async {
    final r = await add('modern', 'crash');
    expect(r.isError, isTrue);
    expect(r.text, contains('exited with code 2'));
    expect(r.text, contains('boom: missing token'));
    expect(r.text, isNot(contains('\x1b')));
    expect(settings.mcpServers, isEmpty);
    final none = await run(
        'mcp_add', {'name': 's', 'command': 'no-such-program'});
    expect(none.text, contains('not found'));
    final version = await add('modern', 'future');
    expect(version.text, contains('2030-01-01'));
    expect((await run('mcp_add', {'name': 'a b', 'command': 'x'})).isError,
        isTrue);
    await allExit();
  });

  test('exit fails the call with stderr, the next call reconnects', () async {
    await add('modern');
    final died = await call('die');
    expect(died.isError, isTrue);
    expect(died.text, contains('exited with code 7'));
    expect(died.text, contains('out of cheese'));
    expect((await call('echo', {'text': 'again'})).text, 'again');
    expect(sandbox.processes, hasLength(2));
  });

  test('timeout and cancel send notifications/cancelled', () async {
    await add('legacy');
    final late_ = await call('slow');
    expect(late_.text, contains('No answer to tools/call'));
    final cancel = Completer<void>();
    final result = run('mcp_call', {'server': 's', 'tool': 'slow'},
        cancelled: cancel.future);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    cancel.complete();
    expect((await result).text, 'Stopped by the user.');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(
        sent().where((m) => m['method'] == 'notifications/cancelled').length,
        2);
    expect((await call('ask')).text, contains('not supported'));
  });

  test('cancel while starting kills the server', () async {
    final cancel = Completer<void>();
    final result = run('mcp_add', {'name': 's', 'command': 'sleep 60'},
        cancelled: cancel.future);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    cancel.complete();
    expect((await result).isError, isTrue);
    await allExit();
    expect(settings.mcpServers, isEmpty);
  });

  test('a server the user turned off stays off', () async {
    await add('modern');
    settings = settings.copyWith(
        mcpServers: [settings.mcpServers.single.copyWith(enabled: false)]);
    expect((await call('echo')).text, contains('turned the server "s" off'));
    expect((await add('legacy')).isError, isTrue);
    expect((await run('mcp_servers', {})).text, 's: turned off by the user');
    await allExit();
  });

  test('a changed command restarts the server', () async {
    await add('modern', 'ok', {'GREETING': 'one'});
    settings = settings.copyWith(mcpServers: [
      settings.mcpServers.single.copyWith(env: {'GREETING': 'two'})
    ]);
    expect((await call('env')).text, 'two');
    expect(sandbox.processes, hasLength(2));
  });

  test('no environment is an error, not a crash', () async {
    settings = AgentSettings(
        mcpServers: [McpServerConfig(name: 's', command: command('modern'))]);
    sandbox.failure = const SandboxException('Ubuntu не установлена.');
    expect((await call('echo')).text, contains('Ubuntu не установлена.'));
  });

  test('locking the app stops the servers', () async {
    final vault = FakeVault(passphrase: 'p', status: VaultStatus.unlocked);
    final container = ProviderContainer(overrides: [
      vaultProvider.overrideWithValue(vault),
      sandboxProvider.overrideWithValue(sandbox),
    ]);
    addTearDown(container.dispose);
    final shared = container.read(mcpHubProvider);
    await shared.add(McpServerConfig(name: 's', command: command('modern')));
    expect((await container.read(agentSettingsProvider.future)).mcpServers,
        hasLength(1));
    expect(sandbox.running, hasLength(1));
    await container.read(vaultStatusProvider.notifier).lock();
    await allExit();
  });
}

