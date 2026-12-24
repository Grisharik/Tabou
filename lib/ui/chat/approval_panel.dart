import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../state/agent_state.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import 'common.dart';
import 'floating_shadow.dart';
import 'tool_info.dart';

/// Taps that were aimed at something else must not allow anything.
const kApprovalGuard = Duration(milliseconds: 400);

/// Shown above the composer while a tool call waits for permission.
class ApprovalPanel extends ConsumerWidget {
  const ApprovalPanel(this.conversationId,
      {required this.maxHeight, super.key});
  final String conversationId;

  /// The room there is between the header and the composer.
  final double maxHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final approval = ref.watch(
        chatProvider(conversationId).select((s) => s.value?.approval));
    if (approval == null) return const SizedBox.shrink();
    return _Panel(
      conversationId,
      approval,
      maxHeight: maxHeight,
      // A new request starts its own guard and scroll position.
      key: ObjectKey(approval),
    );
  }
}

class _Panel extends ConsumerStatefulWidget {
  const _Panel(this.conversationId, this.approval,
      {required this.maxHeight, super.key});
  final String conversationId;
  final ToolApproval approval;
  final double maxHeight;

  @override
  ConsumerState<_Panel> createState() => _PanelState();
}

class _PanelState extends ConsumerState<_Panel> {
  final _scroll = ScrollController();
  final _outer = ScrollController();
  late final Timer _guard;
  bool _armed = false;
  bool _overflows = false;

  @override
  void initState() {
    super.initState();
    _guard = Timer(kApprovalGuard, () => _armed = true);
    // The keyboard would leave no room to read what is being allowed.
    WidgetsBinding.instance.addPostFrameCallback(
        (_) => FocusManager.instance.primaryFocus?.unfocus());
  }

  @override
  void dispose() {
    _guard.cancel();
    _scroll.dispose();
    _outer.dispose();
    super.dispose();
  }

  void _answer(ApprovalAnswer answer) {
    if (!_armed) return;
    ref
        .read(chatProvider(widget.conversationId).notifier)
        .answerApproval(answer);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final info =
        describeCall(widget.approval.call, [widget.approval.tool]);
    final agent = widget.approval.agent;
    final screen = MediaQuery.sizeOf(context).height;
    // Normally the command box takes what the title and the buttons leave.
    // With very little room the whole panel scrolls instead.
    final cramped = widget.maxHeight <
        80 + MediaQuery.textScalerOf(context).scale(110);

    Widget button(String text, ApprovalAnswer answer,
            {Color? fill, required Color color, double size = 17}) =>
        CupertinoButton(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          minimumSize: const Size(44, 44),
          color: fill,
          borderRadius: BorderRadius.circular(14),
          onPressed: () => _answer(answer),
          child: Text(text,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: size, fontWeight: FontWeight.w600, color: color)),
        );

    final title = Padding(
      padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(info.icon, size: 19, color: c.warning),
          const SizedBox(width: 8),
          Expanded(
            child: Semantics(
              header: true,
              liveRegion: true,
              // The whole text is in the box below.
              child: Text(
                  agent == null ? info.title : tr('Subagent “{0}”\n{1}',
                      [agent, info.title]),
                  maxLines: info.detail.isEmpty
                      ? 6
                      : widget.maxHeight < 260
                          ? 1
                          : 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 16,
                      height: 1.25,
                      fontWeight: FontWeight.w600,
                      color: c.text)),
            ),
          ),
        ],
      ),
    );

    final detail = Container(
      key: const ValueKey('approval-detail'),
      width: double.infinity,
      constraints: BoxConstraints(maxHeight: math.max(72, screen * .3)),
      decoration: BoxDecoration(
          color: c.background, borderRadius: BorderRadius.circular(12)),
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) {
          final overflows = n.metrics.maxScrollExtent > 0;
          if (overflows != _overflows) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(() => _overflows = overflows);
            });
          }
          return true;
        },
        child: Scrollbar(
          controller: _scroll,
          thumbVisibility: true,
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.all(10),
            child: SizedBox(
              width: double.infinity,
              child: SelectableText(info.detail,
                  style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 13,
                      height: 1.35,
                      color: c.text)),
            ),
          ),
        ),
      ),
    );

    final hint = Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(tr('Scroll to read everything'),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: c.secondaryText)),
    );
    final body = <Widget>[
      title,
      if (info.detail.isNotEmpty)
        cramped ? detail : Flexible(child: detail),
      if (_overflows) hint,
    ];
    final buttons = <Widget>[
      const SizedBox(height: 10),
      Row(
        children: [
          Expanded(
            child: button(tr('Deny'), ApprovalAnswer.deny,
                fill: c.neutralBubble, color: c.text),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: button(tr('Allow'), ApprovalAnswer.once,
                fill: c.accent, color: c.onUserBubble),
          ),
        ],
      ),
      const SizedBox(height: 2),
      button(tr('Always allow in this chat'), ApprovalAnswer.chat,
          color: c.accent, size: 15),
    ];

    return Align(
      alignment: Alignment.bottomCenter,
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: BoxConstraints(
            maxWidth: kChatMaxWidth,
            maxHeight: math.max(120, widget.maxHeight)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
          child: FloatingShadow(
            child: GlassContainer(
              useOwnLayer: true,
              shape: const LiquidRoundedSuperellipse(borderRadius: 22),
              clipBehavior: Clip.antiAlias,
              child: ColoredBox(
                // Keeps the command readable whatever is behind.
                color: c.surface.withValues(alpha: .9),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                  child: cramped
                      ? Scrollbar(
                          controller: _outer,
                          thumbVisibility: true,
                          child: SingleChildScrollView(
                            controller: _outer,
                            child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [...body, ...buttons]),
                          ),
                        )
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [...body, ...buttons],
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
