import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/background_work.dart';
import '../common/theme.dart';
import 'widgets.dart';

/// The two things Android needs from the user so that work goes on while the
/// app is not on the screen. Empty where there is nothing to allow.
class BackgroundSection extends ConsumerStatefulWidget {
  const BackgroundSection({super.key});

  @override
  ConsumerState<BackgroundSection> createState() => _BackgroundSectionState();
}

class _BackgroundSectionState extends ConsumerState<BackgroundSection> {
  late final BackgroundWork _work = ref.read(backgroundWorkProvider);
  late final AppLifecycleListener _lifecycle;
  BackgroundAccess? _access;

  @override
  void initState() {
    super.initState();
    // The user may have changed it in the system settings.
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    _refresh();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final access = await _work.access();
    if (mounted) setState(() => _access = access);
  }

  Future<void> _ask(Future<void> Function() request) async {
    await request();
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final access = _access;
    if (access == null) return const SizedBox.shrink();
    final c = context.colors;
    Widget row(String title, String about, bool allowed,
            Future<void> Function() request) =>
        Row2(
          title: title,
          subtitle: about,
          trailing: allowed
              ? Icon(CupertinoIcons.check_mark_circled_solid,
                  size: 20, color: c.secure, semanticLabel: tr('Allowed'))
              : Text(tr('Allow'),
                  style: TextStyle(fontSize: 16, color: c.accent)),
          onTap: allowed ? null : () => _ask(request),
        );
    return Section(
      header: tr('Work in the background'),
      footer: tr('Without this Android can stop the work when the app is '
          'minimized or the screen is off. Notifications contain no text from '
          'chats. If you swipe Tabou away from the list of recent apps, the '
          'work ends.'),
      children: [
        row(tr('Notifications'), tr('Work is going on, all done, your permission '
            'is needed'),
            access.notifications, _work.askNotifications),
        row(tr('Do not put the app to sleep'), tr('The work goes on with the screen '
            'off'),
            access.battery, _work.askBattery),
      ],
    );
  }
}
