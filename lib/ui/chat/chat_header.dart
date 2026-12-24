import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../common/round_button.dart';
import '../common/theme.dart';
import '../routes.dart';
import 'attestation_sheet.dart';
import 'options_sheet.dart';
import 'privacy_status.dart';
import 'side_drawer.dart';

const double kHeaderHeight = 56;

/// Floating glass circles over the messages, title in the middle.
class ChatHeader extends ConsumerWidget implements PreferredSizeWidget {
  const ChatHeader(this.conversationId, {super.key});
  final String conversationId;

  @override
  Size get preferredSize => const Size.fromHeight(kHeaderHeight);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final provider = chatProvider(conversationId);
    final (title, wanted, report, verifying, failed) =
        ref.watch(provider.select((s) => (
              s.value?.conversation.title ?? '',
              s.value?.conversation.model,
              s.value?.attestation,
              s.value?.isVerifying ?? false,
              s.value?.protectionFailed ?? false,
            )));
    final choice = pickModel(ref.watch(modelChoicesProvider), wanted);
    final status = choice != null && choice.provider.privacy.isConfidential
        ? privacyStatus(reportFor(choice, report), verifying, failed: failed)
        : null;
    final shown = title.isNotEmpty
        ? title
        : isBotId(conversationId)
            ? tr('Orchestrator')
            : tr('New chat');

    Widget button(IconData icon, String label, VoidCallback onPressed) =>
        RoundButton(icon: Icon(icon), label: label, onPressed: onPressed);

    // The bar has a fixed height, so large text is capped here.
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: GlassAppBar(
        toolbarHeight: kHeaderHeight,
        surfaceStyle: GlassAppBarSurfaceStyle.transparent,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            button(CupertinoIcons.gear, tr('Settings'),
                () => openSettings(context)),
            button(CupertinoIcons.square_pencil, tr('New chat'),
                () => openChat(context, newId(), replace: true)),
          ],
        ),
        title: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              button: true,
              label: tr('{0}, chat settings', [shown]),
              excludeSemantics: true,
              onTap: () => showOptionsSheet(context, conversationId),
              child: GestureDetector(
                key: const ValueKey('chat-title'),
                behavior: HitTestBehavior.opaque,
                onTap: () => showOptionsSheet(context, conversationId),
                child: ConstrainedBox(
                  constraints:
                      BoxConstraints(minHeight: status == null ? 44 : 30),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Keeps a long title off the glass buttons.
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(shown,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                                color: c.text)),
                      ),
                      const SizedBox(width: 3),
                      Icon(CupertinoIcons.chevron_right,
                          size: 12, color: c.secondaryText),
                      const SizedBox(width: 4),
                    ],
                  ),
                ),
              ),
            ),
            if (status != null)
              Semantics(
                button: true,
                label: tr('Protection: {0}', [status.label]),
                excludeSemantics: true,
                onTap: () => showAttestationSheet(context, conversationId),
                child: GestureDetector(
                  key: const ValueKey('privacy-status'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => showAttestationSheet(context, conversationId),
                  child: SizedBox(
                    height: 24,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(status.icon, size: 12, color: status.color(c)),
                        const SizedBox(width: 3),
                        Flexible(
                          child: Text(status.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 11, color: status.color(c))),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
        actions: [
          button(CupertinoIcons.chat_bubble, tr('Chats'),
              () => SideDrawer.of(context).open()),
        ],
      ),
    );
  }
}
