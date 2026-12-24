import 'dart:async';
import 'dart:convert';

import 'package:tabou/agent/sandbox/sandbox.dart';

import '../../support/fake_sandbox.dart';

/// Answers without real processes, which widget tests cannot wait for: an MCP
/// server with two tools for `mcp ...` commands, fixed output for the rest.
class ScriptedSandbox extends FakeSandbox {
  ScriptedSandbox([SandboxPhase phase = SandboxPhase.ready])
      : super(initial: SandboxStatus(phase, sizeBytes: 1288490189));

  final scripted = <ScriptedProcess>[];

  @override
  Future<SandboxProcess> start(String command,
      {String cwd = '/root', Map<String, String> env = const {}}) async {
    if (failure case final f?) throw f;
    commands.add(command);
    final process = ScriptedProcess(command);
    scripted.add(process);
    return process;
  }

  @override
  Future<void> disconnect() async {}
}

class ScriptedProcess implements SandboxProcess {
  ScriptedProcess(this.command) {
    if (command.startsWith('broken')) {
      _end(127, stderr: 'broken: command not found');
    } else if (!command.startsWith('mcp')) {
      _out.add(utf8.encode('Ubuntu 24.04.1 LTS\nПроцессор: aarch64\n'
          'Пользователь: root\n'));
      _end(0);
    }
  }
  final String command;
  final _out = StreamController<List<int>>();
  final _err = StreamController<List<int>>();
  final _exit = Completer<int>();
  bool get exited => _exit.isCompleted;

  void _end(int code, {String? stderr}) {
    if (exited) return;
    if (stderr != null) _err.add(utf8.encode(stderr));
    _out.close();
    _err.close();
    _exit.complete(code);
  }

  @override
  Stream<List<int>> get stdout => _out.stream;
  @override
  Stream<List<int>> get stderr => _err.stream;
  @override
  Future<int> get exitCode => _exit.future;

  @override
  void write(List<int> data) {
    if (!command.startsWith('mcp') || exited) return;
    final m = jsonDecode(utf8.decode(data)) as Map;
    if (m['id'] == null) return;
    final result = switch (m['method']) {
      'server/discover' => {
          'supportedVersions': ['2026-07-28'],
          'capabilities': {'tools': <String, Object?>{}},
        },
      _ => {
          'tools': [
            {'name': 'search'},
            {'name': 'fetch'},
          ],
        },
    };
    _out.add(utf8.encode(
        '${jsonEncode({'jsonrpc': '2.0', 'id': m['id'], 'result': result})}\n'));
  }

  @override
  void closeStdin() => _end(0);
  @override
  void kill() => _end(137);
}
