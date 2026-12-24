import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../agent/browser/address.dart';
import '../../agent/browser/browser.dart';
import '../../l10n/l10n.dart';
import '../common/theme.dart';
import 'browser_screen.dart';

/// Shows that pages are open and opens the browser. Empty without tabs.
class BrowserPill extends ConsumerWidget {
  const BrowserPill(this.conversationId, {super.key});
  final String conversationId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final b = ref.watch(browserProvider(conversationId));
    final tab = b.activeTab;
    if (tab == null) return const SizedBox.shrink();
    final c = context.colors;
    final asks = b.userRequest != null && b.control != BrowserControl.user;
    final status = asks
        ? tr('Your help is needed')
        : switch (b.control) {
            BrowserControl.model => tr('The model is working'),
            BrowserControl.user => tr('You are in control'),
            BrowserControl.free => null,
          };
    final site = tab.isBlank ? tr('New tab') : browserHost(tab.url);
    void open() => Navigator.of(context).push(CupertinoPageRoute<void>(
        builder: (_) => BrowserScreen(conversationId)));

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        button: true,
        label: [tr('Browser'), site, ?status].join(', '),
        excludeSemantics: true,
        onTap: open,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: open,
          child: GlassContainer(
            useOwnLayer: true,
            shape: const LiquidRoundedSuperellipse(borderRadius: 22),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    asks ? CupertinoIcons.hand_raised : CupertinoIcons.globe,
                    size: 18,
                    color: asks ? c.warning : c.accent,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      site,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: c.text,
                      ),
                    ),
                  ),
                  if (status != null) ...[
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: asks ? c.warning : c.secondaryText,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
