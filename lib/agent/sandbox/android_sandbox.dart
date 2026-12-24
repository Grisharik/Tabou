import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import 'sandbox.dart';
import 'sandbox_client.dart';

/// The environment in the companion app. The platform side only installs the
/// app and carries bytes.
class AndroidSandbox implements Sandbox {
  AndroidSandbox({Future<void> Function(bool on)? keepAwake})
      : _keepAwake = keepAwake ?? ((_) async {}) {
    _channel.setMethodCallHandler(_onCall);
    _status.addListener(() {
      // An installation dies with the app; the screen going off is enough.
      final busy = _status.value.phase == SandboxPhase.installing;
      if (busy != _awake) unawaited(_keepAwake(_awake = busy));
    });
  }

  static const _channel = MethodChannel('tabou/sandbox');
  final Future<void> Function(bool on) _keepAwake;
  bool _awake = false;
  final _status =
      ValueNotifier(const SandboxStatus(SandboxPhase.appMissing));

  @override
  ValueListenable<SandboxStatus> get status => _status;

  StreamController<List<int>>? _incoming;
  SandboxClient? _client;
  Future<SandboxClient>? _connecting;

  Future<void> _onCall(MethodCall call) async {
    switch (call.method) {
      case 'data':
        _incoming?.add(call.arguments as Uint8List);
      case 'closed':
        final incoming = _incoming;
        _incoming = null;
        _client = null;
        await incoming?.close();
      case 'installed':
        final problem = switch (call.arguments) {
          'ok' || 'cancelled' => null,
          'blocked' => tr('The system or the phone’s protection blocked '
              'the installation.'),
          'conflict' =>
            tr('The phone has an app with the same name from another '
                'author. Remove it and try again.'),
          'storage' => tr('Not enough space to install.'),
          _ => tr('Could not install the environment app.'),
        };
        if (problem != null) {
          _status.value =
              SandboxStatus(SandboxPhase.appMissing, message: problem);
        } else {
          await refresh();
        }
    }
  }

  @override
  Future<void> refresh() async {
    switch (await _channel.invokeMethod<String>('app')) {
      case 'ok':
        (await _connect()).refresh();
      case 'unsupported':
        _status.value = const SandboxStatus(SandboxPhase.unsupported);
      case 'foreign':
        _status.value = SandboxStatus(SandboxPhase.appMissing,
            message: tr('The environment app is signed with another key, '
                'so Tabou does not use it. Remove it and install it again.'));
      default:
        if (_status.value.phase != SandboxPhase.appMissing) {
          _status.value = const SandboxStatus(SandboxPhase.appMissing);
        }
    }
  }

  @override
  Future<void> installApp() async {
    final answer = await _channel.invokeMethod<String>('installApp');
    switch (answer) {
      case 'permission':
        throw SandboxException(
            tr('Allow Tabou to install apps, come back and tap the button '
                'again.'));
      case 'notBundled':
        throw SandboxException(
            tr('This build of Tabou does not contain the environment app.'));
      case 'failed' || 'unsupported':
        throw SandboxException(
            tr('Could not start installing the environment app.'));
    }
  }

  @override
  Future<void> install() async => (await _connect()).install();

  @override
  Future<void> remove() async => (await _connect()).remove();

  @override
  Future<SandboxProcess> start(String command,
          {String cwd = '/root', Map<String, String> env = const {}}) async =>
      (await _connect()).start(command, cwd: cwd, env: env);

  @override
  Future<void> disconnect() async {
    if (_client == null && _connecting == null) return;
    await _channel.invokeMethod<void>('disconnect');
  }

  Future<SandboxClient> _connect() {
    if (_client case final client?) return Future.value(client);
    return _connecting ??= () async {
      try {
        final incoming = _incoming = StreamController<List<int>>();
        if (await _channel.invokeMethod<bool>('connect') != true) {
          throw SandboxException(
              tr('The environment app does not respond. Check it in the '
                  'settings.'));
        }
        return _client = SandboxClient(
          incoming.stream,
          (data) => _channel.invokeMethod<void>('send', data).ignore(),
          onStatus: (s) => _status.value = s,
        );
      } finally {
        _connecting = null;
      }
    }();
  }
}
