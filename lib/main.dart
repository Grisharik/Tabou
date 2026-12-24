import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'agent/agent_providers.dart';
import 'agent/browser/browser.dart';
import 'agent/browser/browser_tools.dart';
import 'agent/mcp/mcp_tools.dart';
import 'agent/sandbox/android_sandbox.dart';
import 'agent/sandbox/sandbox_tools.dart';
import 'agent/sandbox/unsupported_sandbox.dart';
import 'confidential/gateway.dart';
import 'core/contracts.dart';
import 'core/models.dart';
import 'l10n/l10n.dart';
import 'providers/providers.dart';
import 'state/agent_state.dart';
import 'state/app_state.dart';
import 'state/background_work.dart';
import 'state/file_picker.dart';
import 'state/file_saver.dart';
import 'state/image_picker.dart';
import 'state/language.dart';
import 'storage/secure_vault.dart';
import 'ui/chat/chat_screen.dart';
import 'ui/common/theme.dart';
import 'ui/lock/lock_screen.dart';
import 'ui/lock/recovery_screen.dart';

final supportedLocales = [for (final l in AppLanguage.values) l.locale];

const _proot = 'sandbox/src/main/cpp/proot', _talloc = 'sandbox/src/main/cpp/talloc';

/// What Flutter does not collect by itself: everything that is not a package.
Stream<LicenseEntry> extraLicenses() async* {
  for (final MapEntry(key: asset, value: names) in const {
    'assets/fonts/OFL.txt': ['Allo'],
    'assets/licenses/SQLite3MultipleCiphers.txt': ['SQLite3 Multiple Ciphers'],
    'assets/licenses/Apache-2.0.txt': [
      'Kotlin',
      'kotlinx.coroutines',
      'AndroidX',
      'Tink',
    ],
    '$_proot/COPYING': ['PRoot'],
    '$_talloc/COPYING.LESSER': ['talloc'],
    '$_talloc/COPYING': ['talloc'],
  }.entries) {
    yield LicenseEntryWithLineBreaks(names, await rootBundle.loadString(asset));
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(extraLicenses);
  currentLanguage = await LanguageStore().load();
  await LiquidGlassWidgets.initialize();
  runApp(wrapGlass(Startup(vault: SecureVault())));
}

/// Opens the vault before anything else, and offers a clean start when key and
/// database do not match (for example after the system restored only one).
class Startup extends StatefulWidget {
  const Startup({super.key, required this.vault});
  final Vault vault;
  @override
  State<Startup> createState() => _StartupState();
}

class _StartupState extends State<Startup> {
  bool _ready = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _run(widget.vault.initialize);
  }

  Future<void> _run(Future<void> Function() open) async {
    try {
      await open();
      if (mounted) setState(() => _ready = true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e is StorageException
          ? e.message
          : tr('The secure storage of the device is not available.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) {
      return ProviderScope(
        overrides: [
          vaultProvider.overrideWithValue(widget.vault),
          chatServiceProvider.overrideWith((ref) => HttpChatService(
                gateway: DefaultConfidentialGateway(
                  policy: () async =>
                      (await ref.read(settingsProvider.future)).verify,
                ),
              )),
          sandboxProvider.overrideWith((ref) =>
              defaultTargetPlatform == TargetPlatform.android
                  ? AndroidSandbox(keepAwake: ref.read(keepAwakeProvider))
                  : UnsupportedSandbox()),
          // Any browser can do it for all of them; this one has no chat.
          clearBrowserDataProvider.overrideWith(
              (ref) => () => ref.read(browserProvider('')).clearData()),
          agentToolsProvider.overrideWith((ref, conversationId) => [
                ...sandboxTools(
                    ref.watch(sandboxProvider), chatFolder(conversationId)),
                ...mcpTools(ref.watch(mcpHubProvider)),
                ...browserTools(
                    ref.watch(browserProvider(conversationId).notifier)),
              ]),
        ],
        child: const TabouApp(),
      );
    }
    return MaterialApp(
      locale: currentLanguage.locale,
      supportedLocales: supportedLocales,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      home: _error == null
          ? const _Blank()
          : RecoveryScreen(
              message: _error!,
              onRetry: () => _run(widget.vault.initialize),
              onWipe: () => _run(widget.vault.wipe),
            ),
    );
  }
}

class _Blank extends StatelessWidget {
  const _Blank();
  @override
  Widget build(BuildContext context) =>
      ColoredBox(color: context.colors.background);
}

/// Root widget. The home screen is a chat, as in the reference; the chat list
/// and settings open from its header.
class TabouApp extends ConsumerStatefulWidget {
  const TabouApp({super.key});
  @override
  ConsumerState<TabouApp> createState() => _TabouAppState();
}

class _TabouAppState extends ConsumerState<TabouApp> {
  String _firstChat = newId();
  late final AppLifecycleListener _lifecycle;
  DateTime? _hiddenAt;
  Duration _grace = Duration.zero;
  bool _covered = false;
  static final _isMobile = defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      // On desktop "inactive" only means that another window has the focus.
      onInactive: () {
        if (_isMobile) setState(() => _covered = true);
      },
      onHide: () {
        _hiddenAt = DateTime.now();
        // Leaving for something the app itself opened must not lock it at once.
        _grace = ref.read(grokSignInProvider).isWaiting
            ? const Duration(minutes: 10)
            : ref.read(imagePickerProvider).isOpen ||
                    ref.read(filePickerProvider).isOpen ||
                    ref.read(fileSaverProvider).isOpen ||
                    ref.read(backgroundWorkProvider).isAsking ||
                    ref.read(browserProfileProvider).isChoosingFile
                ? const Duration(minutes: 3)
                : Duration.zero;
      },
      onResume: _onResume,
    );
  }

  Future<void> _onResume() async {
    final since = _hiddenAt;
    _hiddenAt = null;
    var limit = ref.read(settingsProvider).value?.autoLock ?? Duration.zero;
    if (limit < _grace) limit = _grace;
    if (since != null && DateTime.now().difference(since) >= limit) {
      await ref.read(vaultStatusProvider.notifier).lockScreen();
    }
    if (mounted) setState(() => _covered = false);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  /// Decoded photos must not outlive the unlocked session.
  static void _forgetPictures() => PaintingBinding.instance.imageCache
    ..clear()
    ..clearLiveImages();

  @override
  Widget build(BuildContext context) {
    final locked = ref.watch(vaultStatusProvider) == VaultStatus.locked ||
        ref.watch(screenLockProvider);
    ref.listen(vaultStatusProvider, (_, status) {
      if (status != VaultStatus.locked) return;
      _forgetPictures();
      // Whatever still runs in the environment was started for this session.
      ref.read(sandboxProvider).disconnect().ignore();
    });
    ref.listen(screenLockProvider, (_, locked) {
      if (!locked) return;
      _forgetPictures();
      // After unlocking, the user wants to see how the work goes.
      _firstChat = ref.read(activeRepliesProvider).running.firstOrNull ??
          _firstChat;
    });
    final theme = ref.watch(settingsProvider).value?.theme;
    return MaterialApp(
      // A new navigator per lock state: no decrypted screen survives locking.
      key: ValueKey(locked),
      title: 'Tabou',
      locale: ref.watch(languageProvider).locale,
      supportedLocales: supportedLocales,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: switch (theme) {
        AppThemeMode.light => ThemeMode.light,
        AppThemeMode.dark => ThemeMode.dark,
        _ => ThemeMode.system,
      },
      builder: (context, child) => CupertinoUiCompatibilityBridge(
        child: Material(
          type: MaterialType.transparency,
          child: Stack(children: [
            child!,
            // Hides the chat in the app switcher.
            if (_covered)
              Positioned.fill(
                  child: ColoredBox(color: context.colors.background)),
          ]),
        ),
      ),
      home: locked
          ? const LockScreen()
          : ChatScreen(conversationId: _firstChat),
    );
  }
}

/// Glass configuration shared by the app and the widget tests.
Widget wrapGlass(Widget child) => LiquidGlassWidgets.wrap(
      brightnessResolver: Theme.maybeBrightnessOf,
      child: child,
    );
