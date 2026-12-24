import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';

/// What this device currently knows about the protection of the chosen model.
/// Never claims more than the report does.
enum PrivacyStatus {
  unchecked('Not checked', CupertinoIcons.shield),
  verifying('Checking…', CupertinoIcons.shield),
  verified('Checked', CupertinoIcons.checkmark_shield_fill),
  partial('Partly checked', CupertinoIcons.exclamationmark_shield),
  failed('The check failed', CupertinoIcons.xmark_shield_fill);

  const PrivacyStatus(this._label, this.icon);
  final String _label;
  String get label => tr(_label);
  final IconData icon;

  Color color(ChatColors c) => switch (this) {
        verified => c.secure,
        partial => c.warning,
        failed => c.danger,
        _ => c.secondaryText,
      };
}

/// The report, only if it belongs to the model that would be used now.
AttestationReport? reportFor(ModelChoice choice, AttestationReport? r) =>
    r != null &&
            r.modelId == choice.model.id &&
            r.mode == choice.provider.privacy
        ? r
        : null;

PrivacyStatus privacyStatus(AttestationReport? report, bool verifying,
    {bool failed = false}) {
  if (verifying) return PrivacyStatus.verifying;
  if (failed) return PrivacyStatus.failed;
  if (report == null || report.checks.isEmpty) return PrivacyStatus.unchecked;
  if (!report.ok) return PrivacyStatus.failed;
  return report.checks.any((c) => c.status == CheckStatus.skipped)
      ? PrivacyStatus.partial
      : PrivacyStatus.verified;
}

/// The model the chat will use; mirrors `ChatController.currentModel`.
ModelChoice? pickModel(List<ModelChoice> choices, ModelRef? wanted) =>
    choices.where((c) => c.ref == wanted).firstOrNull ?? choices.firstOrNull;
