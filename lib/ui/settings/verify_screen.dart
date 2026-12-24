import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/contracts.dart';
import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import 'widgets.dart';

/// Runs attestation for one enabled model and lists every check.
class VerifyScreen extends ConsumerStatefulWidget {
  const VerifyScreen({super.key, required this.provider});
  final ProviderConfig provider;

  @override
  ConsumerState<VerifyScreen> createState() => _VerifyScreenState();
}

class _VerifyScreenState extends ConsumerState<VerifyScreen> {
  late String? _model = widget.provider.enabledModels.firstOrNull?.id;
  AttestationReport? _report;
  String? _error;
  bool _running = false;

  Future<void> _run() async {
    final model = _model!;
    setState(() {
      _running = true;
      _report = null;
      _error = null;
    });
    AttestationReport? report;
    String? error;
    try {
      report = await ref
          .read(providersProvider.notifier)
          .verify(widget.provider, model);
    } on ConfidentialException catch (e) {
      report = e.report;
      error = e.message;
    } on ProviderException catch (e) {
      error = e.message;
    } catch (_) {
      error = tr('The check could not be done.');
    }
    if (!mounted) return;
    setState(() {
      _running = false;
      if (model != _model) return;
      _report = report;
      _error = error;
    });
  }

  (String, Color) _verdict(AttestationReport r) {
    final c = context.colors;
    if (_error != null || !r.ok) return (tr('The check did not pass'), c.danger);
    if (r.checks.any((x) => x.status == CheckStatus.skipped)) {
      return (tr('Not everything was checked: some steps were skipped'), c.warning);
    }
    if (r.checks.isEmpty) return (tr('Nothing was checked'), c.warning);
    return (tr('All checks passed'), c.secure);
  }

  Widget _check(AttestationCheck check) {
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
    return Row2(
      title: check.title,
      subtitle: check.detail.isEmpty ? word : '$word. ${check.detail}',
      trailing: Icon(icon, color: color, size: 22, semanticLabel: word),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final models = widget.provider.enabledModels;
    final report = _report;
    return GroupedPage(
      title: tr('Protection check'),
      children: [
        if (models.isEmpty)
          Note(tr('First enable at least one model.'))
        else ...[
          Section(header: tr('Model'), children: [
            for (final m in models)
              Row2(
                title: m.label,
                selected: _model == m.id,
                onTap: _running
                    ? null
                    : () => setState(() {
                          _model = m.id;
                          _report = null;
                          _error = null;
                        }),
              ),
          ]),
          Section(children: [
            Row2(
              title: _running ? tr('Checking…') : tr('Check'),
              color: c.accent,
              trailing: _running ? const CupertinoActivityIndicator() : null,
              onTap: _running ? null : _run,
            ),
          ]),
        ],
        if (_error != null) Note(_error!, error: true),
        if (report != null) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 16, 32, 4),
            child: Semantics(
              liveRegion: true,
              child: Text(_verdict(report).$1,
                  style: TextStyle(
                      color: _verdict(report).$2,
                      fontSize: 17,
                      fontWeight: FontWeight.w600)),
            ),
          ),
          Section(children: [for (final x in report.checks) _check(x)]),
          if (report.hardware.isNotEmpty) Note(tr('Hardware: {0}',
              [report.hardware])),
          if (report.keyFingerprint.isNotEmpty)
            Note(tr('Key fingerprint: {0}', [report.keyFingerprint])),
        ],
      ],
    );
  }
}
