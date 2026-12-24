import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Guards the promise on the About screen.
void main() {
  test('no analytics or crash-reporting packages, direct or transitive', () {
    final lock = File('pubspec.lock').readAsStringSync();
    final names = RegExp(r'^  ([a-z0-9_]+):$', multiLine: true)
        .allMatches(lock)
        .map((m) => m[1]!)
        .toList();
    expect(names, contains('http'));
    final banned = RegExp(
        'firebase|sentry|crashlytics|analytics|amplitude|mixpanel|appsflyer|'
        'adjust|datadog|bugsnag|posthog|segment|facebook|matomo|instabug');
    expect(names.where(banned.hasMatch), isEmpty);
  });

  test('app code opens connections only in the provider client', () {
    final offenders = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .where((f) => RegExp(
                r'HttpClient\(|Socket\.connect|WebSocket\.connect|NetworkImage|'
                r'Image\.network|http\.(get|post)\(|http\.Client\(\)')
            .hasMatch(f.readAsStringSync()))
        .map((f) => f.path)
        .toList();
    expect(offenders.where((p) => !p.startsWith('lib/providers/')), isEmpty);
  });
}
