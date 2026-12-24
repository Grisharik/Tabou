import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../agent/compaction.dart';
import '../../core/contracts.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import 'common.dart';

class ContextSection extends ConsumerWidget {
  const ContextSection(this.conversationId, {super.key});
  final String conversationId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final usage = ref.watch(contextUsageProvider(conversationId)).value;
    if (usage == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetLabel(tr('Context')),
        _Overview(usage),
        if (usage.hasMessages) _CompactNow(conversationId),
      ],
    );
  }
}

const _light = [
  Color(0xFF257DE0),
  Color(0xFFF47230),
  Color(0xFF00B894),
  Color(0xFFF2A600),
  Color(0xFFEE7FAC),
  Color(0xFF008A17),
  Color(0xFF6A4CE2),
];
const _dark = [
  Color(0xFF338CED),
  Color(0xFFE76624),
  Color(0xFF00A888),
  Color(0xFFD28E05),
  Color(0xFFE24D8B),
  Color(0xFF0AAC23),
  Color(0xFF9887EF),
];

String _number(int n) => '$n'.replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+$)'),
    (_) => currentLanguage == AppLanguage.ru ? '\u00A0' : ',');

class _Overview extends StatelessWidget {
  const _Overview(this.usage);
  final ContextUsage usage;

  String _name(ContextPart part) => switch (part) {
        ContextPart.instructions => tr('Instructions'),
        ContextPart.tools => tr('Tools'),
        ContextPart.summary => tr('Summary of the start'),
        ContextPart.user => tr('Your messages'),
        ContextPart.assistant => tr('Replies of the model'),
        ContextPart.results => tr('Tool results'),
        ContextPart.images => usage.images == usage.allImages
            ? tr('Pictures: {0}', [usage.images])
            : tr('Pictures: {0} of {1}', [usage.images, usage.allImages]),
      };

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final colors = dark ? _dark : _light;
    final parts = [
      for (final p in ContextPart.values)
        if (usage.tokens[p]! > 0) p,
    ];
    final small = TextStyle(fontSize: 13, color: c.secondaryText);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: dark ? c.neutralBubble : c.surface,
          borderRadius: BorderRadius.circular(14)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 12,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [
              Text(tr('about {0} tokens', [_number(usage.total)]),
                  style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: c.text)),
              if (usage.limit ?? usage.window case final size?)
                Text(
                    usage.limit != null
                        ? tr('compressed at {0}', [_number(size)])
                        : tr('the model holds {0}', [_number(size)]),
                    style: small),
            ],
          ),
          const SizedBox(height: 10),
          ExcludeSemantics(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: CustomPaint(
                size: const Size.fromHeight(10),
                painter: _Bar(
                  [
                    for (final p in parts)
                      (usage.tokens[p]!, colors[p.index]),
                  ],
                  math.max(usage.total, usage.limit ?? usage.window ?? 0),
                  c.separator,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          for (final p in parts)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: MergeSemantics(
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                          color: colors[p.index],
                          borderRadius: BorderRadius.circular(3)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(_name(p),
                          style: TextStyle(fontSize: 15, color: c.text)),
                    ),
                    const SizedBox(width: 10),
                    Text(_number(usage.tokens[p]!),
                        style: TextStyle(
                            fontSize: 15,
                            color: c.secondaryText,
                            fontFeatures: const [
                              FontFeature.tabularFigures(),
                            ])),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Bar extends CustomPainter {
  const _Bar(this.parts, this.size, this.track);
  final List<(int, Color)> parts;
  final int size;
  final Color track;

  @override
  void paint(Canvas canvas, Size box) {
    var left = 0.0;
    for (final (tokens, color) in parts) {
      final width = math.max(2.0, tokens / size * box.width);
      canvas.drawRect(Rect.fromLTWH(left, 0, width, box.height),
          Paint()..color = color);
      left += width + 2;
    }
    if (left < box.width) {
      canvas.drawRect(Rect.fromLTRB(left, 0, box.width, box.height),
          Paint()..color = track);
    }
  }

  @override
  bool shouldRepaint(_Bar old) => true;
}

class _CompactNow extends ConsumerStatefulWidget {
  const _CompactNow(this.conversationId);
  final String conversationId;
  @override
  ConsumerState<_CompactNow> createState() => _CompactNowState();
}

class _CompactNowState extends ConsumerState<_CompactNow>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  final _keep = TextEditingController(text: '10');
  var _everything = true;
  String? _error;

  @override
  void dispose() {
    _keep.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final keep = _everything ? 0 : int.tryParse(_keep.text.trim()) ?? 0;
    if (!_everything && keep < 1) {
      setState(() =>
          _error = tr('Messages to keep: a whole number above zero.'));
      return;
    }
    setState(() => _error = null);
    FocusManager.instance.primaryFocus?.unfocus();
    final navigator = Navigator.of(context, rootNavigator: true);
    try {
      await ref
          .read(chatProvider(widget.conversationId).notifier)
          .compactNow(keep: keep);
    } on ProviderException catch (e) {
      if (mounted) {
        setState(() => _error = e.message);
      } else if (navigator.mounted) {
        await showNotice(navigator.context, e.message);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final c = context.colors;
    final (busy, compacting) = ref.watch(chatProvider(widget.conversationId)
        .select((s) => (
              s.value?.isStreaming ?? false,
              s.value?.isCompacting ?? false,
            )));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetLabel(tr('Compress now')),
        GlassSegmentedControl(
          segments: [
            GlassSegment(label: tr('Everything')),
            GlassSegment(label: tr('Keep the last')),
          ],
          height: 44,
          useOwnLayer: true,
          selectedTextStyle: TextStyle(
              fontFamily: 'Allo', color: c.text, fontWeight: FontWeight.w600),
          unselectedTextStyle:
              TextStyle(fontFamily: 'Allo', color: c.secondaryText),
          selectedIndex: _everything ? 0 : 1,
          onSegmentSelected: (i) => setState(() {
            _everything = i == 0;
            _error = null;
          }),
        ),
        if (!_everything) ...[
          SheetLabel(tr('How many messages to keep')),
          SheetField(_keep,
              placeholder: '10', keyboard: TextInputType.number),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 4, 10),
          child: Text(
              tr('The model replaces the older messages with a summary for '
                  'itself. They stay in the chat.'),
              style: TextStyle(fontSize: 13, color: c.secondaryText)),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
            child: Text(_error!, style: TextStyle(color: c.danger)),
          ),
        CupertinoButton(
          color: dark(context) ? c.neutralBubble : c.surface,
          disabledColor: dark(context) ? c.neutralBubble : c.surface,
          borderRadius: BorderRadius.circular(14),
          onPressed: busy ? null : _start,
          child: Text(
              compacting
                  ? tr('Compressing the context…')
                  : tr('Compress the context'),
              style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: busy ? c.secondaryText : c.accent)),
        ),
      ],
    );
  }

  static bool dark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;
}
