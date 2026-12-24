import 'package:flutter/foundation.dart';

enum SandboxPhase {
  /// Not an Android phone with a 64-bit ARM processor.
  unsupported,

  /// The companion app is not installed, or is an older version.
  appMissing,

  /// The app is there, Ubuntu is not.
  notInstalled,
  installing,
  ready,

  /// Something failed; [SandboxStatus.message] says what.
  failed,
}

@immutable
class SandboxStatus {
  const SandboxStatus(this.phase,
      {this.message = '', this.progress, this.sizeBytes});
  final SandboxPhase phase;

  /// The current step while installing, or the error.
  final String message;

  /// 0..1 while installing, null when unknown.
  final double? progress;
  final int? sizeBytes;
}

/// A failure to reach or use the environment. [message] is in the language
/// of the app.
class SandboxException implements Exception {
  const SandboxException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The Ubuntu environment, which lives in a separate app with its own storage
/// so that nothing in it can reach the chats or the keys.
abstract interface class Sandbox {
  ValueListenable<SandboxStatus> get status;

  Future<void> refresh();

  /// Opens the system installer for the companion app.
  Future<void> installApp();

  /// Downloads and sets up Ubuntu, reporting through [status].
  Future<void> install();

  /// Deletes Ubuntu with everything in it.
  Future<void> remove();

  /// Runs [command] with `bash -lc` as the environment's root. Throws
  /// [SandboxException] when the environment is not ready.
  Future<SandboxProcess> start(String command,
      {String cwd = '/root', Map<String, String> env = const {}});

  /// Kills every process and drops the connection.
  Future<void> disconnect();
}

abstract interface class SandboxProcess {
  /// Single-subscription; both close when the process ends.
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;

  /// 128 + signal when killed; -1 when the connection was lost.
  Future<int> get exitCode;
  void write(List<int> data);
  void closeStdin();

  /// Kills the process and everything it started.
  void kill();
}
