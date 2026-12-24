import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import 'common.dart';
import 'privacy_status.dart';

Future<void> showAttestationSheet(BuildContext context, String conversationId) =>
    showChatSheet(context, (_) => AttestationSheet(conversationId));

class AttestationSheet extends ConsumerStatefulWidget {
  const AttestationSheet(this.conversationId, {super.key});
  final String conversationId;
  @override
  ConsumerState<AttestationSheet> createState() => _AttestationSheetState();
}

class _AttestationSheetState extends ConsumerState<AttestationSheet> {
  String? _error;

  Future<void> _verify() async {
    setState(() => _error = null);
    try {
      await ref
          .read(chatProvider(widget.conversationId).notifier)
          .verifyNow();
    } on ProviderException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = tr('The check could not be done.'));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final chat = ref.watch(chatProvider(widget.conversationId)).value;
    final choice = pickModel(
        ref.watch(modelChoicesProvider), chat?.conversation.model);
    if (chat == null || choice == null) return const SizedBox(height: 80);
    final report = reportFor(choice, chat.attestation);
    // A failed manual check overrides an older successful report.
    final status = _error != null && !chat.isVerifying
        ? PrivacyStatus.failed
        : privacyStatus(report, chat.isVerifying,
            failed: chat.protectionFailed);
    final secondary = TextStyle(fontSize: 13, color: c.secondaryText);

    return SheetList(
      children: [
        Icon(status.icon, size: 40, color: status.color(c)),
        const SizedBox(height: 8),
        Text(status.label,
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 20, fontWeight: FontWeight.w600, color: c.text)),
        const SizedBox(height: 4),
        Text('${choice.provider.name} · ${choice.model.label}',
            textAlign: TextAlign.center, style: secondary),
        const SizedBox(height: 4),
        Text(_modeText(choice.provider.privacy),
            textAlign: TextAlign.center, style: secondary),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(_error!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: c.danger)),
          ),
        const SizedBox(height: 14),
        if (report == null)
          Text(tr('This model has not been checked yet.'),
              textAlign: TextAlign.center, style: secondary)
        else ...[
          _Card([for (final check in report.checks) _Check(check)]),
          const SizedBox(height: 12),
          _Card([
            if (report.hardware.isNotEmpty)
              _Fact(tr('Hardware'), report.hardware),
            if (report.keyFingerprint.isNotEmpty)
              _Fact(tr('Key fingerprint'), report.keyFingerprint, mono: true),
            _Fact(tr('Time of the check'), _time(report.verifiedAt)),
          ]),
        ],
        const SizedBox(height: 16),
        SheetButton(
          label: chat.isVerifying ? tr('Checking…') : tr('Check again'),
          onPressed: chat.isVerifying || chat.isStreaming ? null : _verify,
        ),
      ],
    );
  }

  static String _modeText(PrivacyMode mode) => switch (mode) {
        PrivacyMode.standard => tr('Ordinary HTTPS: the provider sees the '
            'text.'),
        PrivacyMode.teeAttested =>
          tr('TEE: messages go over HTTPS, without end-to-end encryption.'),
        PrivacyMode.veniceE2ee => tr('End-to-end encryption by Venice.'),
        PrivacyMode.nearE2ee => tr('End-to-end encryption by NEAR AI.'),
        PrivacyMode.tinfoilE2ee => tr('End-to-end encryption by Tinfoil.'),
        PrivacyMode.enclave42E2ee => tr('End-to-end encryption by Enclave42.'),
        PrivacyMode.premE2ee => tr('End-to-end encryption by Prem.'),
      };

  static String _time(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    final l = t.toLocal();
    return '${two(l.day)}.${two(l.month)}.${l.year} '
        '${two(l.hour)}:${two(l.minute)}:${two(l.second)}';
  }
}

class _Card extends StatelessWidget {
  const _Card(this.children);
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
          color: dark ? c.neutralBubble : c.surface,
          borderRadius: BorderRadius.circular(18)),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, child) in children.indexed) ...[
            if (i > 0) Divider(height: 0, thickness: .5, color: c.separator),
            child,
          ],
        ],
      ),
    );
  }
}

class _Check extends StatelessWidget {
  const _Check(this.check);
  final AttestationCheck check;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (icon, color, word) = switch (check.status) {
      CheckStatus.passed => (
          CupertinoIcons.checkmark_circle_fill,
          c.secure,
          tr('Passed')
        ),
      CheckStatus.failed => (
          CupertinoIcons.xmark_circle_fill,
          c.danger,
          tr('Failed')
        ),
      CheckStatus.skipped => (
          CupertinoIcons.minus_circle,
          c.warning,
          tr('Skipped')
        ),
    };
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 20, color: color, semanticLabel: word),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(check.title,
                      style: TextStyle(fontSize: 15, color: c.text)),
                  if (check.status != CheckStatus.passed)
                    Text(word, style: TextStyle(fontSize: 13, color: color)),
                  if (check.detail.isNotEmpty)
                    Text(check.detail,
                        style: TextStyle(
                            fontSize: 13, color: c.secondaryText)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value, {this.mono = false});
  final String label, value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: TextStyle(fontSize: 13, color: c.secondaryText)),
          SelectableText(value,
              style: TextStyle(
                  fontSize: mono ? 13 : 15,
                  fontFamily: mono ? 'monospace' : null,
                  color: c.text)),
        ],
      ),
    );
  }
}
