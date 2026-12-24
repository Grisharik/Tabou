import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/main.dart';
import 'package:tabou/ui/settings/about_screen.dart';

import '../../support/fakes.dart';
import 'harness.dart';

void main() {
  testWidgets('the licenses of components that are not packages are shown',
      (tester) async {
    final entries =
        (await tester.runAsync(() => extraLicenses().toList()))!;
    expect(entries.expand((e) => e.packages),
        containsAll(['Allo', 'SQLite3 Multiple Ciphers', 'PRoot', 'talloc']));
    for (final e in entries) {
      expect(e.paragraphs, isNotEmpty);
    }

    LicenseRegistry.addLicense(() => Stream.fromIterable(entries));
    usePhone(tester);
    await tester.pumpWidget(testApp(const AboutScreen(), vault: FakeVault()));
    await settle(tester);
    await tester.scrollUntilVisible(find.text('Лицензии'), 200);
    await tester.tapAndSettle(find.text('Лицензии'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await settle(tester);
    expect(find.text('Tabou'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
