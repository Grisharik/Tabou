import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../common/theme.dart';

const double kChatMaxWidth = 760;

/// Keyboard must not learn from anything typed here.
const bool kImeLearning = false;

Future<void> copyText(String text) =>
    Clipboard.setData(ClipboardData(text: text));

/// A glass sheet that is as tall as its content.
Future<void> showChatSheet(BuildContext context, WidgetBuilder builder) {
  final c = context.colors;
  return GlassModalSheet.show<void>(
    context: context,
    detents: const {GlassSheetDetent.fitted},
    surfaceStyle: GlassSurfaceStyle.solid,
    expandedColor: c.background,
    expandedDarkColor: c.surface,
    builder: (sheetContext) => Material(
      type: MaterialType.transparency,
      child: Padding(
        padding: EdgeInsets.only(
          top: 16,
          bottom: MediaQuery.viewInsetsOf(sheetContext).bottom +
              MediaQuery.paddingOf(sheetContext).bottom,
        ),
        child: builder(sheetContext),
      ),
    ),
  );
}

/// Scrollable sheet body wired to the sheet's drag controller.
class SheetList extends StatelessWidget {
  const SheetList({required this.children, super.key});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scroll = ScrollControllerProvider.of(context);
    return ListView(
      controller: scroll?.controller,
      physics: scroll?.physics,
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
      children: children,
    );
  }
}

/// The sheet's primary action. Label colour is set explicitly: the default
/// contrasting colour is dark in the dark theme.
class SheetButton extends StatelessWidget {
  const SheetButton({required this.label, required this.onPressed, super.key});
  final String label;

  /// Null disables the button.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return CupertinoButton(
      color: c.accent,
      disabledColor: c.neutralBubble,
      borderRadius: BorderRadius.circular(14),
      onPressed: onPressed,
      child: Text(label,
          style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: onPressed == null ? c.secondaryText : c.onUserBubble)),
    );
  }
}

class SheetLabel extends StatelessWidget {
  const SheetLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 14, 4, 6),
        child: Text(text,
            style: TextStyle(
                fontSize: 13, color: context.colors.secondaryText)),
      );
}

class SheetField extends StatelessWidget {
  const SheetField(this.controller,
      {required this.placeholder,
      this.keyboard,
      this.minLines = 1,
      this.maxLines = 1,
      super.key});
  final TextEditingController controller;
  final String placeholder;
  final TextInputType? keyboard;
  final int minLines, maxLines;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return CupertinoTextField(
      controller: controller,
      placeholder: placeholder,
      placeholderStyle: TextStyle(color: c.secondaryText),
      style: TextStyle(fontSize: 16, color: c.text),
      keyboardType:
          keyboard ?? (maxLines > 1 ? TextInputType.multiline : null),
      minLines: minLines,
      maxLines: maxLines,
      enableIMEPersonalizedLearning: kImeLearning,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
          color: dark ? c.neutralBubble : c.surface,
          borderRadius: BorderRadius.circular(14)),
    );
  }
}

class SheetTitle extends StatelessWidget {
  const SheetTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
        child: Semantics(
          header: true,
          child: Text(text,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: context.colors.text)),
        ),
      );
}

// The dialogs take the navigator up front: the widget that opened them may
// be gone by the time a button is pressed.

Future<void> showNotice(BuildContext context, String message) {
  final navigator = Navigator.of(context, rootNavigator: true);
  return GlassDialog.show<void>(
    context: context,
    message: message,
    barrierDismissible: true,
    actions: [
      GlassDialogAction(
          label: 'OK', isPrimary: true, onPressed: navigator.pop),
    ],
  );
}

Future<bool> confirmAction(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
  bool destructive = true,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  void close(bool v) => navigator.pop(v);
  return await GlassDialog.show<bool>(
        context: context,
        title: title,
        message: message,
        actions: [
          GlassDialogAction(label: tr('Cancel'), onPressed: () => close(false)),
          GlassDialogAction(
              label: action,
              isDestructive: destructive,
              isPrimary: !destructive,
              onPressed: () => close(true)),
        ],
      ) ??
      false;
}

/// Links are never opened: the full address is shown and can be copied.
Future<void> showLinkDialog(BuildContext context, String url) {
  final navigator = Navigator.of(context, rootNavigator: true);
  void close() => navigator.pop();
  return GlassDialog.show<void>(
    context: context,
    title: tr('Link'),
    barrierDismissible: true,
    content: ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 220),
      child: SingleChildScrollView(
        child: Text(url,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: context.colors.text)),
      ),
    ),
    actions: [
      GlassDialogAction(label: tr('Close'), onPressed: close),
      GlassDialogAction(
        label: tr('Copy'),
        isPrimary: true,
        onPressed: () {
          copyText(url);
          close();
        },
      ),
    ],
  );
}
