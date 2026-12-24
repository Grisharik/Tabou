import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import 'widgets.dart';

/// How strictly enclaves are checked, and who besides the provider is asked.
class NetworkSecurityScreen extends ConsumerWidget {
  const NetworkSecurityScreen({super.key});

  static Map<CheckSource, (String, String)> get _sources => {
    CheckSource.intel: (
      'Intel',
      tr('Whether the firmware is new and the certificate is not revoked. '
          'Intel learns the processor model of the server.'),
    ),
    CheckSource.amd: (
      'AMD',
      tr('The processor certificate and the list of revoked ones. AMD '
          'learns the processor number of the server. Without this, servers '
          'on AMD may fail the check.'),
    ),
    CheckSource.nvidia: (
      'NVIDIA',
      tr('Firmware and mode of the GPUs. NVIDIA gets their reports. The '
          'signature of the GPUs is checked without this request too.'),
    ),
    CheckSource.registries: (
      tr('Docker Hub and GHCR'),
      tr('Who built the server’s programs, and from which code. The '
          'registry learns which images are checked.'),
    ),
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final settings = ref.watch(settingsProvider).value;
    final policy = settings?.verify ?? const VerifyPolicy();
    void save(VerifyPolicy value) => ref
        .read(settingsProvider.notifier)
        .set(settings!.copyWith(verify: value));

    return GroupedPage(
      title: tr('Network security'),
      children: [
        Section(
          header: tr('Check of protected servers'),
          footer: tr('Forgery, debugging and a foreign key never pass in '
              'either mode. The strict check also does not send a message '
              'when the firmware is out of date, the data could not be '
              'fetched, or the server’s programs can be replaced. With it, '
              'some providers may stop working.'),
          children: [
            for (final (strict, title, subtitle) in [
              (false, tr('Ordinary'), tr('Doubts are shown in the report')),
              (true, tr('Strict'), tr('When in doubt, the message is not sent')),
            ])
              Row2(
                title: title,
                subtitle: subtitle,
                selected: policy.strict == strict,
                onTap: settings == null
                    ? null
                    : () => save(policy.copyWith(strict: strict)),
              ),
          ],
        ),
        Section(
          header: tr('Repeat the check'),
          footer: tr('Between checks, messages are encrypted with the same '
              'checked key. If the server changes the key, the app checks it '
              'again by itself. The check also runs again after Tabou '
              'restarts. Prem and Enclave42 are checked for every message: '
              'their protocol works this way.'),
          children: [
            for (final (reuse, title) in [
              (Duration(minutes: 10), tr('After 10 minutes')),
              (Duration(hours: 1), tr('After an hour')),
              (Duration(hours: 12), tr('After 12 hours')),
            ])
              Row2(
                title: title,
                selected: policy.reuse == reuse,
                onTap: settings == null
                    ? null
                    : () => save(policy.copyWith(reuse: reuse)),
              ),
          ],
        ),
        Section(
          header: tr('Whom to ask during a check'),
          footer: tr('Requests go out only when protected servers are '
              'checked. They never contain messages, keys or the model name, '
              'but the service sees your IP address. A check that is off is '
              'marked as skipped in the report, in strict mode too.'),
          children: [
            for (final MapEntry(key: source, value: (title, subtitle))
                in _sources.entries)
              MergeSemantics(
                child: Row2(
                  title: title,
                  subtitle: subtitle,
                  trailing: GlassSwitch(
                    value: policy.allows(source),
                    activeColor: c.secure,
                    onChanged: (on) {
                      if (settings == null) return;
                      save(policy.copyWith(disabled: {
                        for (final s in CheckSource.values)
                          if (s == source ? !on : !policy.allows(s)) s,
                      }));
                    },
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
