import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/agent/agent_tool.dart';
import 'package:tabou/agent/mcp/mcp_hub.dart';
import 'package:tabou/agent/mcp/mcp_tools.dart';
import 'package:tabou/agent/sandbox/sandbox.dart';
import 'package:tabou/agent/sandbox/sandbox_client.dart';
import 'package:tabou/agent/sandbox/sandbox_tools.dart';
import 'package:tabou/core/tools.dart';

/// Runs the companion app's own code on this computer, with a real Ubuntu.
/// TABOU_ENGINE is a command that serves Connection on stdin and stdout; the
/// first run installs Ubuntu, which downloads about 200 MB.
void main() {
  final engine = Platform.environment['TABOU_ENGINE'];
  final skip = engine == null ? 'TABOU_ENGINE is not set' : false;

  // setUpAll includes the installation.
  late Process process;
  late _EngineSandbox sandbox;

  setUpAll(() async {
    if (engine == null) return;
    process = await Process.start('bash', ['-c', engine]);
    process.stderr.transform(utf8.decoder).listen(stderr.write);
    sandbox = _EngineSandbox(process);
    await sandbox.refresh();
    while (sandbox.status.value.phase != SandboxPhase.ready) {
      final s = sandbox.status.value;
      if (s.phase == SandboxPhase.failed) fail(s.message);
      if (s.phase == SandboxPhase.notInstalled) await sandbox.install();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
  });
  tearDownAll(() async {
    if (engine == null) return;
    await process.stdin.close();
    expect(await process.exitCode, 0);
  });

  Future<ToolOutput> call(List<AgentTool> tools, String name,
          Map<String, Object?> args) =>
      tools.firstWhere((t) => t.spec.name == name).run(
          args, ToolContext(cancelled: Future.any([]), onProgress: (_) {}));

  test('commands: root, output, exit code, stdin, kill', () async {
    final id = await sandbox.start('id -u; echo err >&2; exit 7');
    expect(await utf8.decodeStream(id.stdout), '0\n');
    expect(await utf8.decodeStream(id.stderr), 'err\n');
    expect(await id.exitCode, 7);

    final cat = await sandbox.start('cat | wc -c', cwd: '/tmp');
    cat.write(List.filled(3 << 20, 65));
    cat.closeStdin();
    expect((await utf8.decodeStream(cat.stdout)).trim(), '${3 << 20}');

    final sleep = await sandbox.start('sleep 100');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    sleep.kill();
    expect(await sleep.exitCode, isNot(0));

    final big = await sandbox.start('seq 1 300000');
    final lines =
        await big.stdout.transform(utf8.decoder).transform(const LineSplitter())
            .length;
    expect(lines, 300000);
  }, skip: skip);

  test('a background program outlives its command', () async {
    final tools = sandboxTools(sandbox, '/root/chats/c');
    final started = await call(tools, 'shell', {
      'command': 'python3 -m http.server 8765',
      'background': true,
    });
    expect(started.isError, isFalse, reason: started.text);
    await Future<void>.delayed(const Duration(seconds: 1));
    final got = await call(tools, 'shell',
        {'command': 'curl -s -o /dev/null -w "%{http_code}" localhost:8765'});
    expect(got.text, contains('200'));
    await call(tools, 'shell', {'command': 'pkill -f http.server'});
  }, skip: skip);

  test('files and tools work', () async {
    final tools = sandboxTools(sandbox, '/root/chats/c');
    await call(tools, 'write_file',
        {'path': '/root/a dir/x.py', 'content': 'print("привет")\n'});
    await call(tools, 'edit_file', {
      'path': '/root/a dir/x.py',
      'old_text': 'привет',
      'new_text': 'мир',
    });
    final out =
        await call(tools, 'shell', {'command': 'python3 "/root/a dir/x.py"'});
    expect(out.text, contains('мир'));
    for (final tool in ['node -v', 'npm -v', 'git --version', 'rg --version',
        'pip --version']) {
      final r = await call(tools, 'shell', {'command': tool});
      expect(r.isError, isFalse, reason: '$tool: ${r.text}');
    }
  }, skip: skip);

  test('an MCP server runs inside', () async {
    var settings = const AgentSettings();
    final hub = McpHub(sandbox,
        settings: () async => settings,
        change: (f) async => settings = f(settings));
    final tools = mcpTools(hub);
    await call(sandboxTools(sandbox, '/root/chats/c'), 'write_file', {
      'path': '/root/server.py',
      'content': r'''
import json, sys
for line in sys.stdin:
    m = json.loads(line)
    if m.get("method") == "initialize":
        r = {"protocolVersion": "2025-11-25", "capabilities": {"tools": {}}, "serverInfo": {"name": "t", "version": "1"}}
    elif m.get("method") == "tools/list":
        r = {"tools": [{"name": "add", "description": "adds", "inputSchema": {"type": "object"}}]}
    elif m.get("method") == "tools/call":
        a = m["params"]["arguments"]
        r = {"content": [{"type": "text", "text": str(a["a"] + a["b"])}]}
    elif "id" in m:
        print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "error": {"code": -32601, "message": "no"}}), flush=True)
        continue
    else:
        continue
    print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": r}), flush=True)
''',
    });
    final added = await call(
        tools, 'mcp_add', {'name': 'sum', 'command': 'python3 /root/server.py'});
    expect(added.isError, isFalse, reason: added.text);
    final sum = await call(tools, 'mcp_call', {
      'server': 'sum',
      'tool': 'add',
      'arguments': {'a': 2, 'b': 3},
    });
    expect(sum.text, contains('5'));
    hub.disconnectAll();
  }, skip: skip);
}

class _EngineSandbox implements Sandbox {
  _EngineSandbox(Process process) {
    _client = SandboxClient(process.stdout, process.stdin.add,
        onStatus: (s) => status.value = s);
  }
  late final SandboxClient _client;
  @override
  final ValueNotifier<SandboxStatus> status =
      ValueNotifier(const SandboxStatus(SandboxPhase.installing));
  @override
  Future<void> refresh() async => _client.refresh();
  @override
  Future<void> installApp() async {}
  @override
  Future<void> install() async => _client.install();
  @override
  Future<void> remove() async => _client.remove();
  @override
  Future<SandboxProcess> start(String command,
          {String cwd = '/root', Map<String, String> env = const {}}) async =>
      _client.start(command, cwd: cwd, env: env);
  @override
  Future<void> disconnect() async {}
}
