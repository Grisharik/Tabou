import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../../state/language.dart';
import '../common/theme.dart';
import 'about_screen.dart';
import 'agent_settings_screen.dart';
import 'network_security_screen.dart';
import 'prompts_screen.dart';
import 'provider_editor_screen.dart';
import 'provider_presets_screen.dart';
import 'security_screen.dart';
import 'widgets.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  static Map<AppThemeMode, String> get _themes => {
    AppThemeMode.system: tr('System'),
    AppThemeMode.light: tr('Light'),
    AppThemeMode.dark: tr('Dark'),
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final providers = ref.watch(providersProvider).value ?? const [];
    final settings = ref.watch(settingsProvider).value ?? const AppSettings();
    return GroupedPage(
      title: tr('Settings'),
      children: [
        Section(header: tr('Providers'), children: [
          for (final p in providers)
            Row2(
              key: ValueKey(p.id),
              title: p.name,
              subtitle: tr('Models enabled: {0}', [p.enabledModels.length]),
              chevron: true,
              trailing: p.privacy.isConfidential
                  ? Icon(CupertinoIcons.lock_shield,
                      size: 18,
                      color: context.colors.secondaryText,
                      semanticLabel: tr('Confidential mode'))
                  : null,
              onTap: () => pushPage(context, ProviderEditorScreen(initial: p)),
            ),
          Row2(
            title: tr('Add a provider'),
            color: context.colors.accent,
            onTap: () => pushPage(context, const ProviderPresetsScreen()),
          ),
        ]),
        Section(children: [
          Row2(
            title: tr('System prompts'),
            chevron: true,
            onTap: () => pushPage(context, const PromptsScreen()),
          ),
          Row2(
            title: tr('Environment and tools'),
            chevron: true,
            onTap: () => pushPage(context, const AgentSettingsScreen()),
          ),
          Row2(
            title: tr('Security'),
            chevron: true,
            onTap: () => pushPage(context, const SecurityScreen()),
          ),
          Row2(
            title: tr('Network security'),
            chevron: true,
            onTap: () => pushPage(context, const NetworkSecurityScreen()),
          ),
        ]),
        Section(header: tr('Appearance'), children: [
          for (final e in _themes.entries)
            Row2(
              title: e.value,
              selected: settings.theme == e.key,
              onTap: () => ref
                  .read(settingsProvider.notifier)
                  .set(settings.copyWith(theme: e.key)),
            ),
        ]),
        Section(header: tr('Language'), children: [
          for (final l in AppLanguage.values)
            Row2(
              key: ValueKey('language-${l.name}'),
              title: l.label,
              selected: ref.watch(languageProvider) == l,
              onTap: () => ref.read(languageProvider.notifier).set(l),
            ),
        ]),
        Section(children: [
          Row2(
            title: tr('About'),
            chevron: true,
            onTap: () => pushPage(context, const AboutScreen()),
          ),
        ]),
      ],
    );
  }
}
