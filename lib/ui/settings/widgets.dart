import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../common/round_button.dart';
import '../common/theme.dart';

/// Widest a column of content gets on desktop and tablets.
const kMaxContentWidth = 680.0;

/// Page colour behind inset-grouped sections.
Color groupedBackground(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
        ? context.colors.background
        : context.colors.surface;

Color cardColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
        ? context.colors.surface
        : context.colors.background;

/// Horizontal space that centres a [kMaxContentWidth] column.
double sideInset(BuildContext context) =>
    math.max(0, (MediaQuery.sizeOf(context).width - kMaxContentWidth) / 2);

double topBarInset(BuildContext context) =>
    MediaQuery.paddingOf(context).top + 44;

Future<T?> pushPage<T>(BuildContext context, Widget page) =>
    Navigator.of(context).push<T>(CupertinoPageRoute<T>(builder: (_) => page));

/// Round floating glass button with a tooltip.
class BarButton extends StatelessWidget {
  const BarButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) =>
      RoundButton(icon: Icon(icon), label: label, onPressed: onPressed);
}

class BackBarButton extends StatelessWidget {
  const BackBarButton({super.key});

  @override
  Widget build(BuildContext context) => BarButton(
        icon: CupertinoIcons.chevron_back,
        label: tr('Back'),
        onPressed: () => Navigator.of(context).maybePop(),
      );
}

/// A pushed screen: glass bar over a scrolling inset-grouped column.
class GroupedPage extends StatelessWidget {
  const GroupedPage({
    super.key,
    required this.title,
    this.children = const [],
    this.slivers,
    this.actions,
  });
  final String title;
  final List<Widget> children;

  /// Replaces [children] for long lists that must be built lazily.
  final List<Widget>? slivers;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    final side = sideInset(context);
    return GlassScaffold(
      backgroundColor: groupedBackground(context),
      appBar: GlassAppBar(
        leading: const BackBarButton(),
        title: Text(title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textScaler: MediaQuery.textScalerOf(context)
                .clamp(maxScaleFactor: 1.2)),
        actions: actions,
      ),
      body: CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              side,
              topBarInset(context) + 8,
              side,
              MediaQuery.paddingOf(context).bottom +
                  MediaQuery.viewInsetsOf(context).bottom +
                  24,
            ),
            sliver: SliverMainAxisGroup(
              slivers: slivers ??
                  [
                    SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: children,
                      ),
                    ),
                  ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Solid inset-grouped section.
class Section extends StatelessWidget {
  const Section({
    super.key,
    this.header,
    this.footer,
    required this.children,
  });
  final String? header;
  final String? footer;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => GlassGroupedSection(
        surfaceStyle: GlassSurfaceStyle.solid,
        color: cardColor(context),
        header: header == null ? null : AppFont(child: Text(header!)),
        footer: footer == null ? null : AppFont(child: Text(footer!)),
        dividerIndent: 16,
        children: [for (final child in children) AppFont(child: child)],
      );
}

/// A row of a [Section]. Title and subtitle wrap at large text sizes.
class Row2 extends StatelessWidget {
  const Row2({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.color,
    this.chevron = false,
    this.selected,
  });
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final Color? color;
  final bool chevron;

  /// Non-null makes the row a choice with a check mark.
  final bool? selected;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final end = selected != null
        ? Visibility.maintain(
            visible: selected!,
            child: Icon(CupertinoIcons.check_mark, color: c.accent, size: 20),
          )
        : chevron
            ? Row(mainAxisSize: MainAxisSize.min, children: [
                ?trailing,
                const SizedBox(width: 6),
                Icon(CupertinoIcons.chevron_forward,
                    color: c.secondaryText, size: 16),
              ])
            : trailing;
    return Semantics(
      selected: selected,
      child: GlassListTile(
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        title: AppFont(
            child: Text(title,
                style: TextStyle(
                    color: color ?? c.text,
                    fontSize: 17,
                    fontWeight: FontWeight.w400))),
        subtitle: subtitle == null
            ? null
            : AppFont(
                child: Text(subtitle!,
                    style: TextStyle(color: c.secondaryText, fontSize: 13))),
        trailing: end == null ? null : AppFont(child: end),
        onTap: onTap,
      ),
    );
  }
}

/// Borderless text field that sits inside a [Section].
class SectionField extends StatelessWidget {
  const SectionField({
    super.key,
    required this.controller,
    required this.placeholder,
    this.onChanged,
    this.onSubmitted,
    this.keyboardType,
    this.autocorrect = true,
    this.minLines,
    this.maxLines = 1,
    this.autofocus = false,
    this.fill = const Color(0x00000000),
  });

  /// Background of the field; transparent inside a section.
  final Color fill;
  final TextEditingController controller;
  final String placeholder;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final TextInputType? keyboardType;
  final bool autocorrect;
  final int? minLines;
  final int maxLines;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => Semantics(
        container: true,
        label: placeholder,
        child: GlassTextField(
          controller: controller,
          placeholder: placeholder,
          onChanged: onChanged,
          onSubmitted: onSubmitted,
          keyboardType: keyboardType,
          autocorrect: autocorrect,
          enableSuggestions: autocorrect,
          autofocus: autofocus,
          minLines: minLines,
          maxLines: maxLines,
          surfaceStyle: GlassSurfaceStyle.solid,
          color: fill,
          textStyle: TextStyle(color: context.colors.text, fontSize: 17),
          placeholderStyle:
              TextStyle(color: context.colors.secondaryText, fontSize: 17),
        ),
      );
}

/// Input for API keys and passphrases.
///
/// A plain Cupertino field: the glass fields cannot turn off the keyboard's
/// personalised learning.
class SecretField extends StatefulWidget {
  const SecretField({
    super.key,
    required this.controller,
    required this.placeholder,
    this.onChanged,
    this.onSubmitted,
    this.autofocus = false,
    this.enabled = true,
    this.decoration,
  });
  final TextEditingController controller;
  final String placeholder;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;
  final bool enabled;
  final BoxDecoration? decoration;

  @override
  State<SecretField> createState() => _SecretFieldState();
}

class _SecretFieldState extends State<SecretField> {
  bool _visible = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = _visible ? tr('Hide') : tr('Show');
    return Semantics(
      container: true,
      label: widget.placeholder,
      child: CupertinoTextField(
        controller: widget.controller,
        placeholder: widget.placeholder,
        obscureText: !_visible,
        enabled: widget.enabled,
        autofocus: widget.autofocus,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        smartDashesType: SmartDashesType.disabled,
        smartQuotesType: SmartQuotesType.disabled,
        keyboardType: TextInputType.visiblePassword,
        onChanged: widget.onChanged,
        onSubmitted: widget.onSubmitted,
        decoration: widget.decoration ?? const BoxDecoration(),
        padding: const EdgeInsets.fromLTRB(16, 11, 4, 11),
        style: TextStyle(color: c.text, fontSize: 17),
        placeholderStyle: TextStyle(color: c.secondaryText, fontSize: 17),
        suffix: CupertinoButton(
          padding: EdgeInsets.zero,
          minimumSize: const Size(44, 44),
          onPressed: () => setState(() => _visible = !_visible),
          child: Icon(
            _visible ? CupertinoIcons.eye_slash : CupertinoIcons.eye,
            semanticLabel: label,
            color: c.secondaryText,
            size: 20,
          ),
        ),
      ),
    );
  }
}

/// Explanatory or error text between sections.
class Note extends StatelessWidget {
  const Note(this.text, {super.key, this.error = false});
  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) => Semantics(
        liveRegion: error,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 6),
          child: Text(
            text,
            style: TextStyle(
              color:
                  error ? context.colors.danger : context.colors.secondaryText,
              fontSize: 13,
            ),
          ),
        ),
      );
}

/// Alert with "Cancel" and one confirming action.
Future<bool> confirm(
  BuildContext context, {
  required String title,
  String? message,
  required String action,
  bool destructive = true,
}) async {
  final result = await GlassDialog.show<bool>(
    context: context,
    title: title,
    message: message,
    actions: [
      GlassDialogAction(
        label: tr('Cancel'),
        onPressed: () => Navigator.of(context, rootNavigator: true).pop(false),
      ),
      GlassDialogAction(
        label: action,
        isDestructive: destructive,
        isPrimary: !destructive,
        onPressed: () => Navigator.of(context, rootNavigator: true).pop(true),
      ),
    ],
  );
  return result ?? false;
}

/// Asks before losing edits.
class UnsavedGuard extends StatelessWidget {
  const UnsavedGuard({super.key, required this.dirty, required this.child});
  final bool Function() dirty;
  final Widget child;

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !dirty(),
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          final nav = Navigator.of(context);
          if (await confirm(context,
              title: tr('Close without saving?'),
              message: tr('The changes will be lost.'),
              action: tr('Do not save'))) {
            nav.pop();
          }
        },
        child: child,
      );
}

/// Both confirmations for destroying all data.
Future<bool> confirmWipe(BuildContext context) async {
  if (!await confirm(context,
      title: tr('Delete all data?'),
      message: tr('Chats, providers, keys and prompts will be deleted from '
          'this device.'),
      action: tr('Continue'))) {
    return false;
  }
  if (!context.mounted) return false;
  return confirm(context,
      title: tr('This is irreversible'),
      message: tr('The data cannot be recovered.'),
      action: tr('Delete everything'));
}
