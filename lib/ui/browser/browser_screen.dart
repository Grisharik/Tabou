import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../agent/browser/address.dart';
import '../../agent/browser/browser.dart';
import '../../l10n/l10n.dart';
import '../chat/common.dart';
import '../chat/floating_shadow.dart';
import '../common/round_button.dart';
import '../common/theme.dart';
import 'browser_view.dart';

/// The browser of a chat, shared with its model.
class BrowserScreen extends ConsumerStatefulWidget {
  const BrowserScreen(this.conversationId, {super.key});
  final String conversationId;

  @override
  ConsumerState<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends ConsumerState<BrowserScreen> {
  late final _browser = browserProvider(widget.conversationId);
  final _address = TextEditingController();
  final _focus = FocusNode();
  String _url = '';

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  @override
  void dispose() {
    _focus.dispose();
    _address.dispose();
    super.dispose();
  }

  /// The whole address while editing, the site otherwise.
  String get _shown => _url.isEmpty || _url == 'about:blank'
      ? ''
      : _focus.hasFocus
      ? _url
      : browserHost(_url);

  void _onFocus() {
    setState(() {
      _address.text = _shown;
      if (_focus.hasFocus) {
        _address.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _address.text.length,
        );
      }
    });
  }

  void _go(String input) {
    final url = browserAddress(input);
    if (url == null) {
      if (input.trim().isNotEmpty) {
        showNotice(context, tr('Such an address does not open here.'));
      }
      return;
    }
    _focus.unfocus();
    ref.read(_browser).open(url);
  }

  Future<void> _newTab() async {
    await ref.read(_browser).open('about:blank', newTab: true);
    if (mounted) _focus.requestFocus();
  }

  Future<void> _showTabs() async {
    _focus.unfocus();
    var newTab = false;
    await showChatSheet(
      context,
      (sheet) => _TabList(widget.conversationId, onNewTab: () => newTab = true),
    );
    if (newTab && mounted) await _newTab();
  }

  @override
  Widget build(BuildContext context) {
    final b = ref.watch(_browser);
    final c = context.colors;
    final tab = b.activeTab;
    final blocked = b.controlledByModel;
    final usable = b.isAvailable && !blocked;
    final url = tab?.url ?? '';
    if (url != _url) {
      _url = url;
      // Do not overwrite what the user is typing.
      if (!_focus.hasFocus) _address.text = _shown;
    }
    if (blocked && _focus.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _focus.unfocus());
    }

    return PopScope(
      canPop: blocked || !(tab?.canGoBack ?? false),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) b.back();
      },
      child: Scaffold(
        backgroundColor: c.background,
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
                child: Row(
                  children: [
                    _Round(
                      icon: CupertinoIcons.xmark,
                      label: tr('Close the browser'),
                      // Leaves even when there is page history to go back in.
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: _addressField(usable, url)),
                    const SizedBox(width: 8),
                    tab?.loading == true
                        ? _Round(
                            icon: CupertinoIcons.stop,
                            label: tr('Stop loading'),
                            onPressed: usable ? b.stopLoading : null,
                          )
                        : _Round(
                            icon: CupertinoIcons.arrow_clockwise,
                            label: tr('Reload'),
                            onPressed: usable && tab != null ? b.reload : null,
                          ),
                  ],
                ),
              ),
              SizedBox(
                height: 2,
                child: tab?.loading == true
                    ? Align(
                        alignment: Alignment.centerLeft,
                        child: FractionallySizedBox(
                          widthFactor: (tab!.progress / 100).clamp(.05, 1),
                          child: ColoredBox(
                            color: c.accent,
                            child: const SizedBox.expand(),
                          ),
                        ),
                      )
                    : null,
              ),
              if (b.control != BrowserControl.free) _ControlBanner(b),
              if (b.notice case final notice?) _Notice(trNative(notice), b.dismissNotice),
              Expanded(child: _page(b, tab)),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Row(
                  children: [
                    _Round(
                      icon: CupertinoIcons.chevron_back,
                      label: tr('Back'),
                      onPressed: usable && (tab?.canGoBack ?? false)
                          ? b.back
                          : null,
                    ),
                    const SizedBox(width: 8),
                    _Round(
                      icon: CupertinoIcons.chevron_forward,
                      label: tr('Forward'),
                      onPressed: usable && (tab?.canGoForward ?? false)
                          ? b.forward
                          : null,
                    ),
                    const Spacer(),
                    _Round(
                      key: const ValueKey('tabs'),
                      icon: CupertinoIcons.square_on_square,
                      label: tr('Tabs: {0}', [b.tabs.length]),
                      badge: b.tabs.length,
                      onPressed: usable ? _showTabs : null,
                    ),
                    const SizedBox(width: 8),
                    _Round(
                      icon: CupertinoIcons.plus,
                      label: tr('New tab'),
                      onPressed: usable ? _newTab : null,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _addressField(bool enabled, String url) {
    final c = context.colors;
    final insecure = url.startsWith('http:') && !_focus.hasFocus;
    return FloatingShadow(
      child: GlassContainer(
        useOwnLayer: true,
        shape: const LiquidRoundedSuperellipse(borderRadius: 22),
        child: SizedBox(
          height: 44,
          child: Material(
            type: MaterialType.transparency,
            child: CupertinoTextField(
              key: const ValueKey('address'),
              controller: _address,
              focusNode: _focus,
              enabled: enabled,
              placeholder: tr('Address or search'),
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              textAlign: TextAlign.center,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: kImeLearning,
              onSubmitted: _go,
              decoration: const BoxDecoration(),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              prefix: insecure
                  ? Padding(
                      padding: const EdgeInsets.only(left: 14),
                      child: Icon(
                        CupertinoIcons.lock_slash,
                        size: 16,
                        color: c.warning,
                        semanticLabel: tr('The connection is not protected'),
                      ),
                    )
                  : null,
              style: TextStyle(fontSize: 16, color: c.text),
              placeholderStyle: TextStyle(fontSize: 16, color: c.secondaryText),
            ),
          ),
        ),
      ),
    );
  }

  Widget _page(BrowserController b, BrowserTab? tab) {
    if (!b.isAvailable) {
      return _Message(tr('The browser works only on Android.'));
    }
    if (tab == null) {
      return _Message(tr('Enter an address or a search.'));
    }
    final c = context.colors;
    return Stack(
      fit: StackFit.expand,
      children: [
        // The user's touches must not mix with what the model does.
        AbsorbPointer(
          key: const ValueKey('page'),
          absorbing: b.controlledByModel,
          child: ref.watch(browserViewProvider)(context, widget.conversationId),
        ),
        if (tab.error case final error?)
          ColoredBox(
            color: c.background,
            child: _Message(
              tr('The page did not open.\n{0}', [trNative(error)]),
              action: b.controlledByModel ? null : (tr('Retry'), b.reload),
            ),
          )
        else if (tab.isBlank && !tab.loading && tab.title.isEmpty)
          ColoredBox(
            color: c.background,
            child: _Message(tr('Enter an address or a search.')),
          ),
      ],
    );
  }
}

class _ControlBanner extends StatelessWidget {
  const _ControlBanner(this.b);
  final BrowserController b;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final user = b.control == BrowserControl.user;
    final reason = b.userRequest;
    final title = user ? tr('You are in control') : tr('The model controls the '
        'browser');
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 4, 12, 6),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: c.text,
              ),
            ),
            if (reason != null)
              Text(
                reason,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: c.secondaryText),
              ),
            const SizedBox(height: 8),
            CupertinoButton(
              color: c.accent,
              borderRadius: BorderRadius.circular(22),
              minimumSize: const Size(44, 44),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              onPressed: user ? b.giveBack : b.takeOver,
              child: Text(
                user ? tr('Give back to the model') : tr('Take control'),
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: c.onUserBubble,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice(this.text, this.onClose);
  final String text;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(left: 24, right: 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                text,
                style: TextStyle(fontSize: 13, color: c.secondaryText),
              ),
            ),
            CupertinoButton(
              padding: EdgeInsets.zero,
              minimumSize: const Size(44, 44),
              onPressed: onClose,
              child: Icon(
                CupertinoIcons.xmark_circle_fill,
                size: 18,
                color: c.secondaryText,
                semanticLabel: tr('Hide'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text, {this.action});
  final String text;
  final (String, VoidCallback)? action;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, color: context.colors.secondaryText),
          ),
          if (action case (final label, final onPressed)?) ...[
            const SizedBox(height: 16),
            SheetButton(label: label, onPressed: onPressed),
          ],
        ],
      ),
    ),
  );
}

/// Round glass button, 44 by 44.
class _Round extends StatelessWidget {
  const _Round({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.badge,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final int? badge;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final color = onPressed == null ? c.secondaryText : c.text;
    final count = badge;
    return RoundButton(
      iconSize: 20,
      label: label,
      onPressed: onPressed,
      icon: count == null
          ? Icon(icon, color: color)
          // The number of tabs in a square, as browsers show it.
          : Container(
              width: 22,
              height: 22,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                border: Border.all(color: color, width: 1.8),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '$count',
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  fontSize: 12,
                  height: 1,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ),
    );
  }
}

class _TabList extends ConsumerWidget {
  const _TabList(this.conversationId, {required this.onNewTab});
  final String conversationId;
  final VoidCallback onNewTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final b = ref.watch(browserProvider(conversationId));
    final c = context.colors;
    final usable = !b.controlledByModel;
    return SheetList(
      children: [
        SheetTitle(tr('Tabs')),
        for (final tab in b.tabs)
          Container(
            margin: const EdgeInsets.only(top: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color: c.neutralBubble,
              border: tab == b.activeTab
                  ? Border.all(color: c.accent, width: 2)
                  : null,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    button: true,
                    selected: tab == b.activeTab,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: usable
                          ? () {
                              b.switchTo(tab.id);
                              Navigator.of(context).pop();
                            }
                          : null,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              tab.title.isNotEmpty
                                  ? tab.title
                                  : tab.isBlank
                                  ? tr('New tab')
                                  : browserHost(tab.url),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: c.text,
                              ),
                            ),
                            if (!tab.isBlank)
                              Text(
                                tab.url,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: c.secondaryText,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                CupertinoButton(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(48, 48),
                  onPressed: usable ? () => b.closeTab(tab.id) : null,
                  child: Icon(
                    CupertinoIcons.xmark,
                    size: 18,
                    color: c.secondaryText,
                    semanticLabel: tr('Close the tab'),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 16),
        SheetButton(
          label: tr('New tab'),
          onPressed: usable
              ? () {
                  onNewTab();
                  Navigator.of(context).pop();
                }
              : null,
        ),
      ],
    );
  }
}
