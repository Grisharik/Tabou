import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/agent_providers.dart';
import '../../core/contracts.dart';
import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import '../routes.dart';
import 'widgets.dart';

const _minPassphrase = 8;

/// Deletes everything and leaves a single fresh chat on the stack.
Future<void> wipeAllData(BuildContext context, WidgetRef ref) async {
  final nav = Navigator.of(context);
  await ref.read(clearBrowserDataProvider)();
  await ref.read(vaultStatusProvider.notifier).wipe();
  // A wipe from the lock screen replaces the whole navigator by itself.
  if (!nav.mounted) return;
  nav.popUntil((r) => r.isFirst);
  openChat(nav.context, newId(), replace: true);
}

class SecurityScreen extends ConsumerStatefulWidget {
  const SecurityScreen({super.key});

  @override
  ConsumerState<SecurityScreen> createState() => _SecurityScreenState();
}

class _SecurityScreenState extends ConsumerState<SecurityScreen> {
  static Map<Duration, String> get _delays => {
    Duration.zero: tr('At once'),
    Duration(minutes: 1): tr('After 1 minute'),
    Duration(minutes: 5): tr('After 5 minutes'),
    Duration(minutes: 15): tr('After 15 minutes'),
  };

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final hasPassphrase = ref.watch(vaultStatusProvider) != VaultStatus.open;
    final settings = ref.watch(settingsProvider).value ?? const AppSettings();
    return GroupedPage(
      title: tr('Security'),
      children: [
        Section(
          header: tr('App password'),
          footer: hasPassphrase
              ? tr('A password is set. It cannot be recovered.')
              : tr('Without a password, the database opens with a key from '
                  'the secure storage of the device.'),
          children: [
            Row2(
              title: hasPassphrase ? tr('Change the password') : tr('Set a password'),
              color: c.accent,
              onTap: () => pushPage<void>(
                  context, PassphraseScreen(change: hasPassphrase)),
            ),
            if (hasPassphrase)
              Row2(
                title: tr('Remove the password'),
                color: c.danger,
                onTap: () async {
                  if (await confirm(context,
                          title: tr('Remove the password?'),
                          message: tr('The app will open without a password.'),
                          action: tr('Remove')) &&
                      context.mounted) {
                    await pushPage<void>(context,
                        const PassphraseScreen(change: true, remove: true));
                  }
                },
              ),
          ],
        ),
        if (hasPassphrase) ...[
          Section(header: tr('Lock in the background'), children: [
            for (final e in _delays.entries)
              Row2(
                title: e.value,
                selected: settings.autoLock == e.key,
                onTap: () => ref
                    .read(settingsProvider.notifier)
                    .set(settings.copyWith(autoLock: e.key)),
              ),
          ]),
          Section(children: [
            Row2(
              title: tr('Lock now'),
              color: c.accent,
              onTap: () => ref.read(vaultStatusProvider.notifier).lock(),
            ),
          ]),
        ],
        Section(children: [
          Row2(
            title: tr('Delete all data'),
            color: c.danger,
            onTap: () async {
              if (await confirmWipe(context) && context.mounted) {
                await wipeAllData(context, ref);
              }
            },
          ),
        ]),
      ],
    );
  }
}

class PassphraseScreen extends ConsumerStatefulWidget {
  const PassphraseScreen(
      {super.key, required this.change, this.remove = false});

  /// A passphrase is already set, so the current one is asked for first.
  final bool change;

  /// Take the passphrase off instead of setting a new one.
  final bool remove;

  @override
  ConsumerState<PassphraseScreen> createState() => _PassphraseScreenState();
}

class _PassphraseScreenState extends ConsumerState<PassphraseScreen> {
  final _current = TextEditingController();
  final _first = TextEditingController();
  final _second = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _current.dispose();
    _first.dispose();
    _second.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    final value = _first.text;
    final error = widget.remove
        ? null
        : value.characters.length < _minPassphrase
        ? tr('At least {0} characters.', [_minPassphrase])
        : value != _second.text
            ? tr('The passwords do not match.')
            : null;
    setState(() {
      _error = error;
      _busy = error == null;
    });
    if (error != null) return;
    final nav = Navigator.of(context);
    try {
      final vault = ref.read(vaultStatusProvider.notifier);
      if (widget.change && !await vault.checkPassphrase(_current.text)) {
        if (mounted) {
          setState(() {
            _busy = false;
            _error = tr('The current password is wrong.');
          });
        }
        return;
      }
      widget.remove
          ? await vault.removePassphrase()
          : await vault.setPassphrase(value);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = tr('Could not save the password.');
        });
      }
      return;
    }
    if (mounted) nav.pop();
  }

  @override
  Widget build(BuildContext context) => PopScope(
        // Leaving midway would hide whether the key was changed.
        canPop: !_busy,
        child: GroupedPage(
          title: widget.remove
              ? tr('Remove the password')
              : widget.change
                  ? tr('New password')
                  : tr('Password'),
          children: [
            if (widget.change)
              Section(children: [
                SecretField(
                    key: const ValueKey('current'),
                    controller: _current,
                    placeholder: tr('Current password'),
                    enabled: !_busy,
                    autofocus: true),
              ]),
            if (!widget.remove)
              Section(children: [
              SecretField(
                  key: const ValueKey('pass1'),
                  controller: _first,
                  placeholder: widget.change ? tr('New password') : tr('Password'),
                  enabled: !_busy,
                  autofocus: !widget.change),
              SecretField(
                  key: const ValueKey('pass2'),
                  controller: _second,
                  placeholder: tr('Repeat the password'),
                  enabled: !_busy,
                  onSubmitted: (_) => _save()),
            ]),
            if (_error != null) Note(_error!, error: true),
            if (!widget.remove)
              Note(tr('At least 8 characters. The password cannot be '
                  'recovered: if you forget it, you can only delete all data.')),
            Section(children: [
              Row2(
                title: widget.remove
                    ? tr('Remove the password')
                    : _busy
                        ? tr('Saving…')
                        : tr('Save the password'),
                color: context.colors.accent,
                trailing: _busy ? const CupertinoActivityIndicator() : null,
                onTap: _busy ? null : _save,
              ),
            ]),
          ],
        ),
      );
}
