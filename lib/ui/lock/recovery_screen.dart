import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../common/theme.dart';
import '../settings/widgets.dart';

/// Shown when the history cannot be opened at startup.
class RecoveryScreen extends StatelessWidget {
  const RecoveryScreen({
    super.key,
    required this.message,
    required this.onRetry,
    required this.onWipe,
  });
  final String message;
  final VoidCallback onRetry, onWipe;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: groupedBackground(context),
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(children: [
                Icon(CupertinoIcons.exclamationmark_triangle,
                    size: 40, color: c.warning),
                const SizedBox(height: 16),
                Text(tr('The history does not open'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: c.text,
                        fontSize: 22,
                        fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Text(message,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: c.secondaryText, fontSize: 15)),
                const SizedBox(height: 24),
                CupertinoButton.filled(
                    onPressed: onRetry, child: Text(tr('Try again'))),
                CupertinoButton(
                  onPressed: () async {
                    if (await confirm(context,
                        title: tr('Start over?'),
                        message: tr('All chats, providers and keys on this '
                            'device will be deleted. This is irreversible.'),
                        action: tr('Delete everything'))) {
                      onWipe();
                    }
                  },
                  child: Text(tr('Delete the data and start over'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: c.danger)),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
