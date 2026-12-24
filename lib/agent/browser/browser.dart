import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../core/contracts.dart';
import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/agent_state.dart';
import '../../state/app_state.dart';

/// The native side of the browser, faked in tests.
abstract interface class BrowserPlatform {
  bool get isAvailable;

  /// Receives `state`, `notice`, `dialog` and `chooser` events.
  void listen(void Function(String event, Object? data) onEvent);
  Future<Object?> invoke(String method, [Map<String, Object?>? args]);

  /// Closes the tabs for good.
  void dispose();
}

/// One of the browsers behind the channel: every chat has its own.
class ChannelBrowserPlatform implements BrowserPlatform {
  ChannelBrowserPlatform(this._browser);
  final String _browser;

  static final _listeners = <String, void Function(String, Object?)>{};
  static const _channel = MethodChannel('tabou/browser');

  @override
  bool get isAvailable =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  void listen(void Function(String event, Object? data) onEvent) {
    if (!isAvailable) return;
    _listeners[_browser] = onEvent;
    _channel.setMethodCallHandler((call) async {
      final event = call.arguments as Map;
      _listeners[event['browser']]?.call(call.method, event['data']);
    });
  }

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? args]) =>
      _channel.invokeMethod<Object?>(method, {...?args, 'browser': _browser});

  @override
  void dispose() {
    if (_listeners.remove(_browser) != null) invoke('dispose').ignore();
  }
}

/// A failure the model can react to; [message] is English.
class BrowserFailure implements Exception {
  const BrowserFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

@immutable
class BrowserTab {
  const BrowserTab({
    required this.id,
    this.url = '',
    this.title = '',
    this.progress = 0,
    this.loading = false,
    this.canGoBack = false,
    this.canGoForward = false,
    this.error,
  });
  final int id;
  final String url, title;

  /// 0..100.
  final int progress;
  final bool loading, canGoBack, canGoForward;

  /// Why the page did not load.
  final String? error;

  bool get isBlank => url.isEmpty || url == 'about:blank';
}

/// Who is using the browser.
enum BrowserControl {
  /// No run of the model: the page is the user's.
  free,

  /// A run uses the browser; the user has to take over first.
  model,

  /// The user took over; the model waits.
  user,
}

/// What the model was shown about an element, for titles that stay true.
typedef BrowserElement = ({String name, String url});

/// What the browsers of all chats share: cookies and other site data, so that
/// signing in once is enough, and the memory of the phone.
class BrowserProfile {
  BrowserProfile({this.keepData});

  /// Asked before the first page: without it data of an earlier run is erased.
  final Future<bool> Function()? keepData;

  /// The system file picker is open for a page.
  bool isChoosingFile = false;

  /// Browsers with pages, the one used last at the end.
  final _recent = <BrowserController>[];
  static const _maxOpen = 4;

  Future<void>? _prepared;

  Future<void> _prepare(Future<void> Function() clear) =>
      _prepared ??= () async {
        final keep = keepData;
        if (keep != null && !await keep()) await clear();
      }();

  /// Notes that [browser] is in use. Pages of a chat that nobody has used for
  /// long make room, never those a model or the user is working with.
  Future<void> _use(BrowserController browser) async {
    _recent
      ..remove(browser)
      ..removeWhere((b) => b.tabs.isEmpty)
      ..add(browser);
    if (_recent.length <= _maxOpen) return;
    final idle = _recent
        .where((b) => b != browser && b.control == BrowserControl.free)
        .firstOrNull;
    if (idle == null) return;
    _recent.remove(idle);
    await idle._user(() => idle.command('closeAll'));
  }
}

class BrowserController extends ChangeNotifier {
  BrowserController(
    this._platform, {
    Future<String> Function()? script,
    BrowserProfile? profile,
    this.idleAfter = const Duration(minutes: 3),
  })  : _profile = profile ?? BrowserProfile(),
        _script = script ??
            (() => rootBundle.loadString('assets/browser/agent.js')) {
    _platform.listen(_onEvent);
  }

  final BrowserPlatform _platform;
  final BrowserProfile _profile;
  final Future<String> Function() _script;

  /// Frees the browser when nobody called [runEnded]; null never does.
  final Duration? idleAfter;

  List<BrowserTab> _tabs = const [];
  int? _activeId;
  BrowserControl _control = BrowserControl.free;
  String? _userRequest, _notice;
  bool _missing = false;
  bool _disposed = false;

  List<BrowserTab> get tabs => _tabs;
  BrowserTab? get activeTab =>
      _tabs.where((t) => t.id == _activeId).firstOrNull;
  bool get isAvailable => _platform.isAvailable && !_missing;
  BrowserControl get control => _control;
  bool get controlledByModel => _control == BrowserControl.model;

  /// Why the model asks the user to take over.
  String? get userRequest => _userRequest;

  /// Something the page tried that is not supported, in English, see [trNative].
  String? get notice => _notice;

  // ------------------------------------------------------------------ events

  void _onEvent(String event, Object? data) {
    if (_disposed || data is! Map) return;
    switch (event) {
      case 'state':
        _apply(data);
        return;
      case 'notice':
        _notice = data['text'] as String;
        if (controlledByModel) {
          _report('The page tried something the browser does not do '
              '(download, unsupported link or sign-in method).');
        }
      case 'dialog':
        _report('The page showed a ${data['type']} dialog, answered '
            '${data['type'] == 'beforeunload' ? 'by leaving' : 'by dismissing it'}: '
            '${jsonEncode(data['message'])}');
      case 'chooser':
        _profile.isChoosingFile = data['open'] == true;
    }
    notifyListeners();
  }

  void _apply(Object? state) {
    if (_disposed || state is! Map) return;
    _activeId = state['active'] as int?;
    _tabs = [
      for (final t in (state['tabs'] as List).cast<Map>())
        BrowserTab(
          id: t['id'] as int,
          url: t['url'] as String? ?? '',
          title: t['title'] as String? ?? '',
          progress: t['progress'] as int? ?? 0,
          loading: t['loading'] as bool? ?? false,
          canGoBack: t['canGoBack'] as bool? ?? false,
          canGoForward: t['canGoForward'] as bool? ?? false,
          error: t['error'] as String?,
        ),
    ];
    notifyListeners();
  }

  // ---------------------------------------------------------------- commands

  Future<Object?> _invoke(String method, [Map<String, Object?>? args]) async {
    if (!isAvailable) {
      throw const BrowserFailure(
          'The browser is not available on this platform.');
    }
    try {
      return await _platform.invoke(method, args);
    } on MissingPluginException {
      _missing = true;
      notifyListeners();
      throw const BrowserFailure(
          'The browser is not available on this platform.');
    } on PlatformException catch (e) {
      throw BrowserFailure(e.message ?? 'The browser failed.');
    }
  }

  /// A command that answers with the new state.
  Future<void> command(String method, [Map<String, Object?>? args]) async =>
      _apply(await _invoke(method, args));

  Future<void> load(String url, {bool newTab = false}) async {
    await _profile._prepare(() => _invoke('clearData'));
    await _profile._use(this);
    await command('open', {'url': url, 'newTab': newTab});
  }

  /// For the buttons of the page: failures become a notice.
  Future<void> _user(Future<void> Function() action) async {
    try {
      await action();
    } on BrowserFailure {
      _notice = tr('That did not work. Try again.');
      notifyListeners();
    }
  }

  Future<void> open(String url, {bool newTab = false}) =>
      _user(() => load(url, newTab: newTab));
  Future<void> switchTo(int id) => _user(() => command('switch', {'id': id}));
  Future<void> closeTab(int id) => _user(() => command('close', {'id': id}));
  Future<void> back() => _user(() => command('back'));
  Future<void> forward() => _user(() => command('forward'));
  Future<void> reload() => _user(() => command('reload'));
  Future<void> stopLoading() => _user(() => command('stop'));

  /// Closes the tabs of all chats and forgets cookies, site data, cache and history.
  Future<void> clearData() async {
    if (!isAvailable) return;
    _elements.clear();
    await _user(() => command('clearData'));
  }

  /// The app locked: nothing that shows page content may stay.
  Future<void> lock({required bool keepData}) async {
    runEnded();
    _elements.clear();
    _reports.clear();
    _notice = null;
    if (_profile._prepared == null || !isAvailable) return;
    await _user(() => command(keepData ? 'closeAll' : 'clearData'));
  }

  void dismissNotice() {
    _notice = null;
    notifyListeners();
  }

  // --------------------------------------------------------------- hand-over

  int _calls = 0;
  Timer? _idle;
  Completer<void>? _handedBack;
  bool _userHadControl = false;
  final _reports = <String>[];

  void _report(String text) {
    if (_reports.length < 8) _reports.add(text);
  }

  void _setControl(BrowserControl value) {
    final wasModel = controlledByModel;
    _control = value;
    if (wasModel != controlledByModel && isAvailable) {
      unawaited(command('setModelControl', {'model': controlledByModel})
          .catchError((Object _) {}));
    }
    notifyListeners();
  }

  void takeOver() {
    if (_control == BrowserControl.user) return;
    _idle?.cancel();
    _userHadControl = true;
    _handedBack ??= Completer<void>();
    _setControl(BrowserControl.user);
  }

  void giveBack() {
    if (_control != BrowserControl.user) return;
    _userRequest = null;
    _setControl(BrowserControl.model);
    _release();
    if (_calls == 0) _startIdle();
  }

  /// The model finished or was stopped: the browser is the user's again.
  void runEnded() {
    _idle?.cancel();
    _userRequest = null;
    _userHadControl = _userHadControl || _control == BrowserControl.user;
    _setControl(BrowserControl.free);
    _release();
  }

  void _release() {
    final waiting = _handedBack;
    _handedBack = null;
    waiting?.complete();
  }

  void _startIdle() {
    _idle?.cancel();
    final after = idleAfter;
    if (after != null && controlledByModel) _idle = Timer(after, runEnded);
  }

  /// A tool call starts. Ends with [endCall].
  void beginCall() {
    _calls++;
    _idle?.cancel();
    if (_control == BrowserControl.free) _setControl(BrowserControl.model);
  }

  void endCall() {
    _calls--;
    if (_calls == 0 && !_disposed) _startIdle();
  }

  /// Completes when the user does not hold the browser, or on [cancelled].
  Future<void> whenReleased(Future<void> cancelled) async {
    while (_control == BrowserControl.user) {
      var stopped = false;
      await Future.any([
        _handedBack!.future,
        cancelled.then((_) => stopped = true),
      ]);
      if (stopped) return;
    }
  }

  /// Asks the user to take over and waits until control is handed back.
  Future<void> requestUser(String reason, Future<void> cancelled) async {
    _userRequest = reason;
    _handedBack ??= Completer<void>();
    final done = _handedBack!.future;
    notifyListeners();
    await Future.any([done, cancelled]);
  }

  /// True once after the user had the browser.
  bool takeUserHadControl() {
    final had = _userHadControl;
    // Still in their hands: the next result must say it again.
    _userHadControl = _control == BrowserControl.user;
    return had;
  }

  bool get userHadControl => _userHadControl;

  List<String> takeReports() {
    final out = [..._reports];
    _reports.clear();
    return out;
  }

  // -------------------------------------------------------------- page agent

  /// The page cannot guess where the agent keeps its refs.
  final _key = '__tabou_${Random.secure().nextInt(1 << 32)}';
  int _nextRef = 1;
  final _elements = <String, BrowserElement>{};

  BrowserElement? element(Object? ref) => _elements[ref];

  Future<Map<String, Object?>> agent(String op,
      [Map<String, Object?> args = const {}]) async {
    // Everything that reaches the page is JSON, never spliced-in source.
    final command = jsonEncode({
      ...args,
      'op': op,
      'key': _key,
      'nextRef': _nextRef,
    });
    final source = await _script();
    final url = activeTab?.url ?? '';
    Map<String, Object?> result;
    try {
      final raw = await _invoke('eval', {'script': '$source($command)'})
          .timeout(const Duration(seconds: 15));
      result = (jsonDecode(jsonDecode(raw! as String) as String) as Map)
          .cast<String, Object?>();
    } on BrowserFailure {
      rethrow;
    } catch (_) {
      throw const BrowserFailure('The page did not answer.');
    }
    if (result['ok'] != true) {
      throw BrowserFailure(
          result['error'] as String? ?? 'The page did not answer.');
    }
    _nextRef = result['nextRef'] as int? ?? _nextRef;
    if (result['names'] case final Map names) {
      for (final e in names.entries) {
        _elements[e.key as String] = (name: e.value as String, url: url);
      }
      while (_elements.length > 4000) {
        _elements.remove(_elements.keys.first);
      }
    }
    return result;
  }

  /// [rect] cuts out a part: left, top, right and bottom as fractions of the
  /// screen.
  Future<ChatImage> screenshot([List<double>? rect]) async {
    final r = (await _invoke(
        'screenshot', {'maxSide': 1568, 'rect': ?rect}))! as Map;
    return ChatImage(
        bytes: r['bytes'] as Uint8List,
        width: r['width'] as int,
        height: r['height'] as int);
  }

  /// Waits for a navigation to start and end: load finished (or 10 s) and then
  /// 400 ms of quiet.
  Future<void> settle(bool Function() stop) async {
    const step = 100;
    var quiet = 0;
    for (var total = 0; total < 10000 && quiet < 400 && !stop(); total += step) {
      await Future<void>.delayed(const Duration(milliseconds: step));
      quiet = activeTab?.loading == true ? 0 : quiet + step;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _idle?.cancel();
    _control = BrowserControl.free;
    _release();
    _profile._recent.remove(this);
    _platform.dispose();
    super.dispose();
  }
}

final browserPlatformProvider = Provider.family<BrowserPlatform, String>(
    (_, conversationId) => ChannelBrowserPlatform(conversationId));

final browserProfileProvider = Provider<BrowserProfile>((ref) => BrowserProfile(
    keepData: () async =>
        (await ref.read(agentSettingsProvider.future)).keepBrowserData));

/// The browser of a chat, by conversation id. It stays while the app runs, so
/// that a model can work in one chat while the user reads another.
final browserProvider =
    ChangeNotifierProvider.family<BrowserController, String>((ref, id) {
  final controller = BrowserController(
    ref.watch(browserPlatformProvider(id)),
    profile: ref.watch(browserProfileProvider),
  );
  // Remembered while unlocked: after locking the settings cannot be read.
  var keep = false;
  ref.listen(agentSettingsProvider, (_, next) {
    if (ref.read(vaultStatusProvider) == VaultStatus.locked) return;
    if (!next.isLoading && next.hasValue) keep = next.value!.keepBrowserData;
  }, fireImmediately: true);
  ref.listen(vaultStatusProvider, (_, status) {
    if (status == VaultStatus.locked) unawaited(controller.lock(keepData: keep));
  });
  return controller;
});
