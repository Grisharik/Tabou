import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart' show showLicensePage;

import '../../l10n/l10n.dart';
import 'widgets.dart';

class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  @override
  Widget build(BuildContext context) => GroupedPage(
        title: tr('About'),
        children: [
          Section(header: tr('Privacy'), children: [
            Row2(title: tr('No analytics and no crash reports')),
            Row2(title: tr('The app has no servers of its own')),
            Row2(
              title: tr('The app itself contacts only providers'),
              subtitle: tr('The app sends requests only to the providers '
                  'you added. There is no telemetry.'),
            ),
            Row2(
              title: tr('The exception: checks of protected servers'),
              subtitle: tr('They need data from Intel, AMD, NVIDIA and '
                  'image registries. Messages do not go there, and every '
                  'request can be turned off in “Network security”.'),
            ),
            Row2(
              title: tr('The history is encrypted on the device'),
              subtitle: tr('Chats, API keys and prompts are kept in an '
                  'encrypted database.'),
            ),
          ]),
          Section(header: tr('Environment and browser'), children: [
            Row2(
              title: tr('Programs and websites go online by themselves'),
              subtitle: tr('What the model installs and runs in the '
                  'environment, and the websites it opens, can use the '
                  'internet. The environment downloads Ubuntu itself during '
                  'installation.'),
            ),
            Row2(
              title: tr('Open source components'),
              subtitle: tr('The environment uses proot (GPL-2.0) and '
                  'talloc (LGPL-3.0). Their source code: '
                  'github.com/Grisharik/tabou, folder sandbox.'),
            ),
          ]),
          Section(header: tr('License'), children: [
            Row2(
              title: 'GNU GPL 3.0',
              subtitle: tr('Tabou is free software: anyone may use, study, '
                  'change and share it under the terms of this license.'),
            ),
            Row2(
              title: tr('Open Source Licenses'),
              subtitle: tr('Texts of the licenses of Tabou and of everything '
                  'it contains.'),
              chevron: true,
              onTap: () =>
                  showLicensePage(context: context, applicationName: 'Tabou'),
            ),
          ]),
        ],
      );
}
