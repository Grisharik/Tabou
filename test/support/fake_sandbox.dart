import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:tabou/agent/sandbox/sandbox.dart';

/// Runs commands with `bash -c` on this machine, each in a process group of its
/// own so that kill() takes everything it started.
class FakeSandbox implements Sandbox {
  FakeSandbox(
      {SandboxStatus initial = const SandboxStatus(SandboxPhase.ready),
      this.chats})
      : status = ValueNotifier(initial);

  /// Stands in for /root/chats, which an ordinary user cannot make.
  final String? chats;

  @override
  final ValueNotifier<SandboxStatus> status;

  final commands = <String>[];
  final processes = <FakeProcess>[];

  /// What the settings page asked for.
  final calls = <String>[];

  /// Makes start() fail like a sandbox that is not ready.
  SandboxException? failure;

  Iterable<FakeProcess> get running => processes.where((p) => !p.exited);

  @override
  Future<SandboxProcess> start(String command,
      {String cwd = '/root', Map<String, String> env = const {}}) async {
    if (failure case final f?) throw f;
    commands.add(command);
    if (chats case final dir?) command = command.replaceAll('/root/chats', dir);
    final p = await Process.start('setsid', ['bash', '-c', command],
        // An ordinary user of this machine may not enter /root.
        workingDirectory: cwd == '/root' ? Directory.systemTemp.path : cwd,
        environment: env);
    final process = FakeProcess(p);
    processes.add(process);
    return process;
  }

  @override
  Future<void> refresh() async => calls.add('refresh');
  @override
  Future<void> installApp() async => calls.add('installApp');
  @override
  Future<void> install() async => calls.add('install');
  @override
  Future<void> remove() async {
    calls.add('remove');
    status.value = const SandboxStatus(SandboxPhase.notInstalled);
  }

  @override
  Future<void> disconnect() async {
    for (final p in running.toList()) {
      p.kill();
    }
  }
}

class FakeProcess implements SandboxProcess {
  FakeProcess(this._process) {
    _process.stdin.done.catchError((Object _) {});
    _process.exitCode.then((_) => exited = true);
  }
  final Process _process;
  bool exited = false;
  bool killed = false;
  bool stdinClosed = false;

  int get pid => _process.pid;

  @override
  Stream<List<int>> get stdout => _process.stdout;
  @override
  Stream<List<int>> get stderr => _process.stderr;
  @override
  Future<int> get exitCode =>
      _process.exitCode.then((c) => c < 0 ? 128 - c : c);
  @override
  void write(List<int> data) {
    if (!stdinClosed) _process.stdin.add(data);
  }

  @override
  void closeStdin() {
    if (stdinClosed) return;
    stdinClosed = true;
    unawaited(_process.stdin.close().catchError((Object _) {}));
  }

  @override
  void kill() {
    killed = true;
    Process.runSync('kill', ['-KILL', '--', '-$pid']);
    _process.kill(ProcessSignal.sigkill);
  }
}
