import 'package:cupertino_ui/cupertino_ui.dart';

import 'chat/chat_screen.dart';
import 'browser/browser_screen.dart';
import 'settings/agent_settings_screen.dart';
import 'settings/settings_screen.dart';

/// Navigation between screens owned by different files goes through here.
void openChat(BuildContext context, String conversationId,
        {bool replace = false}) =>
    _go(context, ChatScreen(conversationId: conversationId), replace);
void openSettings(BuildContext context) =>
    _go(context, const SettingsScreen(), false);
void openAgentSettings(BuildContext context) =>
    _go(context, const AgentSettingsScreen(), false);
void openBrowser(BuildContext context, String conversationId) =>
    _go(context, BrowserScreen(conversationId), false);

void _go(BuildContext context, Widget page, bool replace) {
  final route = CupertinoPageRoute<void>(builder: (_) => page);
  final nav = Navigator.of(context);
  replace ? nav.pushReplacement(route) : nav.push(route);
}
