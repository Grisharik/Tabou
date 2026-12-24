import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/main.dart';
import 'package:tabou/state/app_state.dart';
import 'package:tabou/ui/common/theme.dart';

import '../../support/fakes.dart';

/// The same shell as TabouApp, with [home] instead of the chat screen.
class _App extends ConsumerWidget {
  const _App(this.home, this.locked, this.brightness, this.textScale);
  final Widget home;
  final Widget? locked;
  final Brightness brightness;
  final double textScale;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isLocked = ref.watch(vaultStatusProvider) == VaultStatus.locked;
    return MaterialApp(
      key: ValueKey(isLocked),
      debugShowCheckedModeBanner: false,
      theme: buildTheme(brightness),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        // ignore: deprecated_member_use
        child: CupertinoUiCompatibilityBridge(
          child:
              Material(type: MaterialType.transparency, child: child!),
        ),
      ),
      home: isLocked && locked != null ? locked! : home,
    );
  }
}

Widget testApp(
  Widget home, {
  required FakeVault vault,
  FakeChatService? service,
  Widget? locked,
  Brightness brightness = Brightness.light,
  double textScale = 1,
  List<Override> overrides = const [],
}) =>
    ProviderScope(
      overrides: [
        ...overrides,
        vaultProvider.overrideWithValue(vault),
        chatServiceProvider.overrideWithValue(service ?? FakeChatService()),
      ],
      child: wrapGlass(_App(home, locked, brightness, textScale)),
    );

void usePhone(WidgetTester tester, [Size size = const Size(393, 852)]) {
  tester.view.physicalSize = size * 2;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
}

/// Lets futures, debounces and route animations finish.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

extension TesterX on WidgetTester {
  Future<void> tapAndSettle(Finder finder) async {
    // A focused field may still be scrolling itself into view. Kept short:
    // the lock screen test taps during a 2 s wait.
    await pump();
    await pump(const Duration(milliseconds: 300));
    // Not under the floating header.
    await Scrollable.ensureVisible(element(finder), alignment: 0.5);
    await pump();
    await tap(finder);
    await settle(this);
  }
}

/// The editable text inside the widget with [key].
Finder field(String key) => find.descendant(
    of: find.byKey(ValueKey(key)), matching: find.byType(EditableText));
