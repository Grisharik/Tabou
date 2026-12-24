import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

/// Palette taken from the iMessage-style references.
@immutable
class ChatColors extends ThemeExtension<ChatColors> {
  const ChatColors({
    required this.background,
    required this.surface,
    required this.accent,
    required this.userBubble,
    required this.onUserBubble,
    required this.neutralBubble,
    required this.text,
    required this.secondaryText,
    required this.separator,
    required this.secure,
    required this.warning,
    required this.danger,
  });
  final Color background, surface, accent, userBubble, onUserBubble;
  final Color neutralBubble, text, secondaryText, separator;

  /// Verified confidential / failed / partly verified.
  final Color secure, warning, danger;

  static const light = ChatColors(
    background: Color(0xFFFFFFFF),
    surface: Color(0xFFF2F2F7),
    accent: Color(0xFF007AFF),
    userBubble: Color(0xFF2F87FC),
    onUserBubble: Color(0xFFFFFFFF),
    neutralBubble: Color(0xFFE9E9EB),
    text: Color(0xFF000000),
    secondaryText: Color(0xFF6E6E73),
    separator: Color(0x1F000000),
    secure: Color(0xFF248A3D),
    warning: Color(0xFFB25000),
    danger: Color(0xFFD70015),
  );
  static const dark = ChatColors(
    background: Color(0xFF000000),
    surface: Color(0xFF1C1C1E),
    accent: Color(0xFF0A84FF),
    userBubble: Color(0xFF0B7BF0),
    onUserBubble: Color(0xFFFFFFFF),
    neutralBubble: Color(0xFF26262A),
    text: Color(0xFFFFFFFF),
    secondaryText: Color(0xFF98989F),
    separator: Color(0x26FFFFFF),
    secure: Color(0xFF30D158),
    warning: Color(0xFFFF9F0A),
    danger: Color(0xFFFF453A),
  );

  @override
  ChatColors copyWith() => this;
  @override
  ChatColors lerp(ChatColors? other, double t) =>
      other == null || t < .5 ? this : other;
}

extension ChatColorsX on BuildContext {
  ChatColors get colors => Theme.of(this).extension<ChatColors>()!;
}

ThemeData buildTheme(Brightness b) {
  final c = b == Brightness.dark ? ChatColors.dark : ChatColors.light;
  return ThemeData(
    brightness: b,
    colorScheme: ColorScheme.fromSeed(seedColor: c.accent, brightness: b)
        .copyWith(primary: c.accent, surface: c.background),
    scaffoldBackgroundColor: c.background,
    fontFamily: 'Allo',
    // Material's tracking is tuned for Roboto and looks loose in Allo.
    textTheme: const TextTheme(
      bodyLarge: TextStyle(letterSpacing: 0),
      bodyMedium: TextStyle(letterSpacing: 0),
      bodySmall: TextStyle(letterSpacing: 0),
      labelLarge: TextStyle(letterSpacing: 0),
      labelMedium: TextStyle(letterSpacing: 0),
      labelSmall: TextStyle(letterSpacing: 0),
    ),
    cupertinoOverrideTheme: NoDefaultCupertinoThemeData(
      primaryColor: c.accent,
      textTheme: CupertinoTextThemeData(
        textStyle: TextStyle(fontFamily: 'Allo', fontSize: 17, color: c.text),
      ),
    ),
    splashFactory: NoSplash.splashFactory,
    extensions: [c],
  );
}

/// Restores the app font under glass widgets that replace the default text
/// style with one that names no family.
class AppFont extends StatelessWidget {
  const AppFont({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => DefaultTextStyle.merge(
      style: const TextStyle(fontFamily: 'Allo'), child: child);
}
