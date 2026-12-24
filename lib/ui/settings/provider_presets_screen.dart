import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../providers/providers.dart';
import '../../state/app_state.dart';
import 'provider_editor_screen.dart';
import 'widgets.dart';

class ProviderPresetsScreen extends StatelessWidget {
  const ProviderPresetsScreen({super.key});

  void _open(BuildContext context, ProviderConfig config) =>
      Navigator.of(context).pushReplacement(CupertinoPageRoute<void>(
          builder: (_) => ProviderEditorScreen(initial: config, isNew: true)));

  @override
  Widget build(BuildContext context) => GroupedPage(
        title: tr('New provider'),
        children: [
          Section(children: [
            for (final p in providerPresets)
              Row2(
                key: ValueKey(p.name),
                title: p.name,
                subtitle: p.note.isEmpty ? null : p.note,
                chevron: true,
                onTap: () => _open(
                  context,
                  ProviderConfig(
                    id: newId(),
                    // Custom servers are named by the user.
                    name: p.baseUrl.isEmpty ? '' : p.name,
                    kind: p.kind,
                    baseUrl: p.baseUrl,
                    privacy: p.privacy,
                    grokSubscription: p.grokSubscription,
                  ),
                ),
              ),
          ]),
        ],
      );
}
