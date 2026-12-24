import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
// Comes with flutter_markdown_plus; only its element types are needed.
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../common/theme.dart';
import 'common.dart';

/// Model output as Markdown. Nothing here may touch the network: a remote
/// image or an opened link would leak the chat to a third party.
class MarkdownView extends StatelessWidget {
  const MarkdownView(this.text, {this.color, super.key});
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final base = TextStyle(fontSize: 17, height: 1.35, color: color ?? c.text);
    TextStyle heading(double size) =>
        base.copyWith(fontSize: size, fontWeight: FontWeight.w700, height: 1.25);
    return MarkdownBody(
      data: text,
      softLineBreak: true,
      imageBuilder: (uri, title, alt) =>
          _BlockedImage(url: uri.toString(), alt: alt ?? title ?? ''),
      onTapLink: (label, href, title) {
        if (href != null) showLinkDialog(context, href);
      },
      builders: {'pre': _CodeBuilder()},
      inlineSyntaxes: [_LineBreak()],
      checkboxBuilder: (checked) => Padding(
        padding: const EdgeInsets.only(right: 6, top: 2),
        child: Icon(
            checked
                ? CupertinoIcons.checkmark_circle_fill
                : CupertinoIcons.circle,
            size: 19,
            color: checked ? c.accent : c.secondaryText,
            semanticLabel: checked ? tr('Completed') : tr('Not done')),
      ),
      // The package reads the SDK's own Material theme, which this app does not
      // provide; its Cupertino fallback works without one.
      styleSheetTheme: MarkdownStyleSheetBaseTheme.cupertino,
      styleSheet: MarkdownStyleSheet(
        p: base,
        a: base.copyWith(color: c.accent),
        h1: heading(22),
        h2: heading(20),
        h3: heading(18),
        h4: heading(17),
        h5: heading(17),
        h6: heading(17),
        strong: const TextStyle(fontWeight: FontWeight.w600),
        em: const TextStyle(fontStyle: FontStyle.italic),
        code: base.copyWith(
            fontSize: 15,
            fontFamily: 'monospace',
            backgroundColor: c.surface),
        listBullet: base,
        checkbox: base,
        del: const TextStyle(decoration: TextDecoration.lineThrough),
        blockSpacing: 10,
        blockquote: base.copyWith(color: c.secondaryText),
        blockquotePadding: const EdgeInsets.only(left: 12),
        blockquoteDecoration: BoxDecoration(
            border: Border(left: BorderSide(color: c.separator, width: 3))),
        codeblockPadding: EdgeInsets.zero,
        codeblockDecoration: const BoxDecoration(),
        tableHead: base.copyWith(fontSize: 15, fontWeight: FontWeight.w600),
        tableBody: base.copyWith(fontSize: 15),
        tableHeadAlign: TextAlign.left,
        tableBorder: TableBorder.all(
            color: c.separator, borderRadius: BorderRadius.circular(12)),
        tableHeadCellsDecoration: BoxDecoration(color: c.surface),
        tableCellsPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        tablePadding: EdgeInsets.zero,
        tableScrollbarThumbVisibility: false,
        // A wide table scrolls sideways.
        tableColumnWidth: const _ColumnWidth(),
        horizontalRuleDecoration: BoxDecoration(
            border: Border(top: BorderSide(color: c.separator))),
      ),
    );
  }
}

/// As wide as the text needs, but long text wraps instead of making the
/// column many screens wide.
class _ColumnWidth extends IntrinsicColumnWidth {
  const _ColumnWidth();
  static const _max = 220.0;

  @override
  double maxIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) =>
      math.max(minIntrinsicWidth(cells, containerWidth),
          math.min(_max, super.maxIntrinsicWidth(cells, containerWidth)));
}

/// Models write `<br>` where Markdown has no line break, as in table cells.
class _LineBreak extends md.InlineSyntax {
  _LineBreak() : super(r'<br\s*/?>', caseSensitive: false);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Element.empty('br'));
    return true;
  }
}

class _CodeBuilder extends MarkdownElementBuilder {
  @override
  Widget? visitText(md.Text text, TextStyle? preferredStyle) => null;

  @override
  Widget visitElementAfterWithContext(BuildContext context, md.Element element,
      TextStyle? preferredStyle, TextStyle? parentStyle) {
    var language = '';
    final first = element.children?.firstOrNull;
    if (first is md.Element) {
      language =
          (first.attributes['class'] ?? '').replaceFirst('language-', '');
    }
    final code = element.textContent;
    return CodeBlock(
      code: code.endsWith('\n') ? code.substring(0, code.length - 1) : code,
      language: language,
    );
  }
}

class CodeBlock extends StatelessWidget {
  const CodeBlock({required this.code, this.language = '', super.key});
  final String code;
  final String language;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
          color: c.surface, borderRadius: BorderRadius.circular(14)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const SizedBox(width: 14),
              Expanded(
                child: Text(language,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: c.secondaryText)),
              ),
              _CopyButton(code),
            ],
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            child: Text(code,
                softWrap: false,
                style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 14,
                    height: 1.4,
                    color: c.text)),
          ),
        ],
      ),
    );
  }
}

class _CopyButton extends StatefulWidget {
  const _CopyButton(this.code);
  final String code;
  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<_CopyButton> {
  bool _copied = false;

  @override
  void didUpdateWidget(_CopyButton old) {
    super.didUpdateWidget(old);
    if (old.code != widget.code) _copied = false;
  }

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tr('Copy the code'),
        child: CupertinoButton(
          padding: EdgeInsets.zero,
          minimumSize: const Size(44, 44),
          onPressed: () {
            copyText(widget.code);
            setState(() => _copied = true);
          },
          child: Icon(
              _copied
                  ? CupertinoIcons.checkmark
                  : CupertinoIcons.doc_on_doc,
              size: 16,
              color: context.colors.secondaryText,
              semanticLabel: tr('Copy the code')),
        ),
      );
}

class _BlockedImage extends StatelessWidget {
  const _BlockedImage({required this.url, required this.alt});
  final String url, alt;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    // Data URIs can be enormous and are not worth showing.
    final shown = url.length > 80 ? '${url.substring(0, 80)}…' : url;
    return GestureDetector(
      onTap: () => showLinkDialog(context, url),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
            color: c.surface, borderRadius: BorderRadius.circular(10)),
        child: Text(
          tr('The picture was not loaded{0}\n{1}',
              [alt.isEmpty ? '' : ': $alt', shown]),
          style: TextStyle(fontSize: 13, color: c.secondaryText),
        ),
      ),
    );
  }
}
