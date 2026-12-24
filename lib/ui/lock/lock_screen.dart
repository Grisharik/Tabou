import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import '../settings/security_screen.dart';
import '../settings/widgets.dart';

/// Seconds to wait after the given number of wrong passwords in a row.
int lockDelaySeconds(int failures) =>
    failures < 3 ? 0 : math.min(30, 1 << math.min(failures - 2, 5));

class LockScreen extends ConsumerStatefulWidget {
  const LockScreen({super.key});

  @override
  ConsumerState<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends ConsumerState<LockScreen> {
  final _password = TextEditingController();
  Timer? _timer;
  int _failures = 0;
  int _wait = 0;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _timer?.cancel();
    _password.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    if (_busy || _wait > 0 || _password.text.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    // Unlocking replaces this screen, so nothing after it may rely on it.
    final vault = ref.read(vaultStatusProvider.notifier);
    try {
      await vault.unlock(_password.text);
    } on WrongPassphraseException {
      if (!mounted) return;
      _failures++;
      _password.clear();
      setState(() {
        _busy = false;
        _error = tr('Wrong password');
      });
      _startDelay(lockDelaySeconds(_failures));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = tr('Could not open the storage');
      });
    }
  }

  void _startDelay(int seconds) {
    _timer?.cancel();
    if (seconds == 0) return;
    setState(() => _wait = seconds);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      setState(() => _wait--);
      if (_wait <= 0) t.cancel();
    });
  }

  Future<void> _forgot() async {
    if (!await confirm(context,
        title: tr('Forgot the password?'),
        message: tr('It cannot be recovered. You can only delete all data '
            'and start over.'),
        action: tr('Delete the data'))) {
      return;
    }
    if (!mounted) return;
    if (await confirm(context,
            title: tr('This is irreversible'),
            message: tr('All chats, providers and keys will be deleted.'),
            action: tr('Delete everything')) &&
        mounted) {
      await wipeAllData(context, ref);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final blocked = _busy || _wait > 0;
    return GlassScaffold(
      backgroundColor: groupedBackground(context),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(CupertinoIcons.lock_fill,
                      size: 40, color: c.secondaryText),
                  const SizedBox(height: 16),
                  Semantics(
                    header: true,
                    child: Text(tr('Enter the password'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: c.text,
                            fontSize: 22,
                            fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(height: 24),
                  SecretField(
                    controller: _password,
                    placeholder: tr('Password'),
                    enabled: !_busy,
                    autofocus: true,
                    onSubmitted: (_) => _unlock(),
                    decoration: BoxDecoration(
                        color: cardColor(context),
                        borderRadius: BorderRadius.circular(22)),
                  ),
                  SizedBox(
                    height: MediaQuery.textScalerOf(context).scale(36),
                    child: Center(
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          _wait > 0
                              ? tr('{0}. Try again in {1} s',
                                  [_error ?? '', _wait])
                              : _error ?? '',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: c.danger, fontSize: 13),
                        ),
                      ),
                    ),
                  ),
                  Center(
                    child: GlassButton.custom(
                      label: tr('Unlock'),
                      onTap: _unlock,
                      enabled: !blocked,
                      width: 240,
                      height: math.max(
                          50, MediaQuery.textScalerOf(context).scale(40)),
                      shape: const LiquidRoundedSuperellipse(borderRadius: 100),
                      style: GlassButtonStyle.prominent,
                      useOwnLayer: true,
                      child: _busy
                          ? const CupertinoActivityIndicator(
                              color: Colors.white)
                          : Text(tr('Unlock'),
                              style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 17,
                                  fontWeight: FontWeight.w600)),
                    ),
                  ),
                  const SizedBox(height: 12),
                  CupertinoButton(
                    onPressed: _busy ? null : _forgot,
                    child: Text(tr('Forgot the password?'),
                        style: TextStyle(fontSize: 15)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
