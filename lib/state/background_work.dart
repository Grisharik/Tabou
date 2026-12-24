import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import 'app_state.dart';

/// What Android lets the app do while it is not on the screen.
@immutable
class BackgroundAccess {
  const BackgroundAccess({required this.notifications, required this.battery});

  /// Notifications may be shown.
  final bool notifications;

  /// The system does not put the app to sleep.
  final bool battery;

  bool get complete => notifications && battery;
}

final backgroundWorkProvider = Provider<BackgroundWork>((ref) {
  final work = BackgroundWork(
      onStop: () => ref.read(activeRepliesProvider).stopAll());
  ref.onDispose(work.dispose);
  return work;
});

/// Keeps the app running while a model works, with the notification Android
/// asks for in return. The notifications never contain anything from a chat:
/// they can be read on the lock screen.
class BackgroundWork {
  BackgroundWork({required Future<void> Function() onStop}) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'stop') await onStop();
    });
  }
  static const _channel = MethodChannel('tabou/work');
  final _running = <String>{};

  /// The app is behind a system dialog it opened itself.
  bool get isAsking => _asking;
  bool _asking = false;

  static bool get _visible =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed ||
      WidgetsBinding.instance.lifecycleState == null;

  void begin(String id) {
    _running.add(id);
    if (_running.length == 1) {
      _call('start', {
        'title': tr('Tabou is working'),
        'text': tr('You can minimize the app'),
        'stop': tr('Stop'),
        ..._channels(),
      });
    }
  }

  void end(String id) {
    if (!_running.remove(id) || _running.isNotEmpty) return;
    // "done" is shown only to a user who is elsewhere.
    _call('stop', {
      'done': !_visible,
      'title': tr('The work is finished'),
      'text': tr('Open to see the result'),
      ..._channels(),
    });
  }

  void needsUser() {
    if (_visible) return;
    _call('needsUser', {
      'title': tr('Your permission is needed'),
      'text': tr('The model waits for an answer in the chat'),
      ..._channels(),
    });
  }

  /// Names of the kinds of notifications in the system settings.
  static Map<String, String> _channels() => {
        'work': tr('Work in progress'),
        'news': tr('Finished work and questions'),
      };

  /// Null where there is nothing to allow.
  Future<BackgroundAccess?> access() async {
    final r = await _call('access');
    return r is Map
        ? BackgroundAccess(
            notifications: r['notifications'] == true,
            battery: r['battery'] == true)
        : null;
  }

  Future<void> askNotifications() => _ask('askNotifications');
  Future<void> askBattery() => _ask('askBattery');

  Future<void> _ask(String method) async {
    _asking = true;
    try {
      await _call(method);
    } finally {
      _asking = false;
    }
  }

  Future<Object?> _call(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } on MissingPluginException {
      return null; // Desktop and tests.
    } on PlatformException {
      // Android can refuse; the work then goes on while the app is open.
      return null;
    }
  }

  void dispose() => _channel.setMethodCallHandler(null);
}
