import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/contracts.dart';
import '../../l10n/l10n.dart';
import '../../providers/providers.dart';
import '../../state/agent_state.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import 'widgets.dart';

/// Signs a provider in to xAI in the user's own browser.
class GrokAccountSection extends ConsumerStatefulWidget {
  const GrokAccountSection({
    super.key,
    required this.providerId,
    required this.onSave,
    required this.onSignedIn,
  });
  final String providerId;

  /// Saves the provider, which must exist before it can hold an account.
  final Future<bool> Function() onSave;
  final VoidCallback onSignedIn;

  @override
  ConsumerState<GrokAccountSection> createState() => _GrokAccountSectionState();
}

class _GrokAccountSectionState extends ConsumerState<GrokAccountSection> {
  bool _busy = false;
  DeviceCode? _code;
  String? _error;

  /// Counts attempts, so that a cancelled one stops waiting.
  int _attempt = 0;

  Future<void> _signIn() async {
    final attempt = ++_attempt;
    final signIn = ref.read(grokSignInProvider);
    final controller = ref.read(providersProvider.notifier);
    bool current() => mounted && attempt == _attempt;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      if (!await widget.onSave()) return;
      final code = await signIn.begin();
      if (!current()) return;
      setState(() => _code = code);
      final waiting = signIn.wait(code, () => !current());
      await _openPage(code);
      final account = await waiting;
      if (account == null) return;
      await controller.setAccount(widget.providerId, account);
      if (current()) widget.onSignedIn();
    } on ProviderException catch (e) {
      error = e.message;
    } catch (_) {
      error = tr('Could not sign in.');
    } finally {
      if (current()) {
        setState(() {
          _busy = false;
          _code = null;
          _error = error;
        });
      }
    }
  }

  Future<void> _openPage(DeviceCode code) async {
    if (await ref.read(openPageProvider)(code.page) || !mounted) return;
    setState(() => _error = tr('No browser was found. Open {0} yourself.',
        [code.page]));
  }

  void _cancel() {
    _attempt++;
    setState(() {
      _busy = false;
      _code = null;
      _error = null;
    });
  }

  Future<void> _signOut() async {
    if (!await confirm(
      context,
      title: tr('Sign out of the xAI account?'),
      message:
          tr('Tabou will forget the sign-in. You can also revoke the '
              'access in the xAI account settings.'),
      action: tr('Sign out'),
    )) {
      return;
    }
    await ref
        .read(providersProvider.notifier)
        .setAccount(widget.providerId, null);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final signedIn = ref.watch(
      providersProvider.select(
        (s) => (s.value ?? const []).any(
          (p) => p.id == widget.providerId && p.account != null,
        ),
      ),
    );
    final code = _code;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Section(
          header: tr('xAI account'),
          footer:
              tr('Requests go to api.x.ai and use your subscription. The '
                  'sign-in page may call the app Grok Build. xAI decides '
                  'which programs and plans can sign in.'),
          children: [
            if (signedIn) ...[
              Row2(
                title: tr('Signed in'),
                trailing: Icon(
                  CupertinoIcons.check_mark_circled_solid,
                  size: 20,
                  color: CupertinoColors.systemGreen,
                ),
              ),
              Row2(title: tr('Sign out'), color: c.danger, onTap: _signOut),
            ] else if (code != null) ...[
              Row2(
                title: code.userCode,
                subtitle: tr('Code for the xAI page, tap to copy'),
                onTap: () =>
                    Clipboard.setData(ClipboardData(text: code.userCode)),
              ),
              Row2(
                title: tr('Open the page again'),
                color: c.accent,
                onTap: () => _openPage(code),
              ),
              Row2(
                title: tr('Copy the link'),
                subtitle: tr('Another browser or another device will do'),
                color: c.accent,
                onTap: () =>
                    Clipboard.setData(ClipboardData(text: '${code.page}')),
              ),
              Row2(
                title: tr('Waiting for confirmation'),
                trailing: const CupertinoActivityIndicator(),
                subtitle: tr('Tap to cancel'),
                onTap: _cancel,
              ),
            ] else
              Row2(
                title: tr('Sign in with the browser'),
                color: c.accent,
                trailing: _busy ? const CupertinoActivityIndicator() : null,
                onTap: _busy ? null : _signIn,
              ),
          ],
        ),
        if (_error != null) Note(_error!, error: true),
      ],
    );
  }
}
