import 'package:flutter/foundation.dart';

import '../../l10n/l10n.dart';
import 'sandbox.dart';

/// Stands in where there is no environment: every platform but Android.
class UnsupportedSandbox implements Sandbox {
  static SandboxException get _error => SandboxException(tr('The environment is available '
      'only on Android.'));

  @override
  final ValueListenable<SandboxStatus> status =
      ValueNotifier(const SandboxStatus(SandboxPhase.unsupported));

  @override
  Future<void> refresh() async {}
  @override
  Future<void> installApp() async => throw _error;
  @override
  Future<void> install() async => throw _error;
  @override
  Future<void> remove() async => throw _error;
  @override
  Future<SandboxProcess> start(String command,
          {String cwd = '/root', Map<String, String> env = const {}}) async =>
      throw _error;
  @override
  Future<void> disconnect() async {}
}
