import '../core/contracts.dart';
import '../core/models.dart';
import '../l10n/l10n.dart';
import 'crypto.dart';

/// Collects the verification steps shown to the user. A failed step throws.
class Checks {
  Checks(this.mode, this.modelId, this.now, {this.strict = false});

  final PrivacyMode mode;
  final String modelId;
  final DateTime now;
  final bool strict;
  final _list = <AttestationCheck>[];
  final _hardware = <String>{};
  String _fingerprint = '';

  /// Prefixed to step titles while one of several enclaves is being checked.
  String scope = '';

  void _add(String title, CheckStatus status, String detail) =>
      _list.add(AttestationCheck('$scope$title', status, detail));

  void pass(String title, [String detail = '']) =>
      _add(title, CheckStatus.passed, detail);

  /// For anything that was not cryptographically checked on this device.
  void skip(String title, String detail) {
    final seen = _list.any(
      (c) => c.title == '$scope$title' && c.detail == detail,
    );
    if (!seen) _add(title, CheckStatus.skipped, detail);
  }

  /// For a check that could not be made, or that ended with a warning rather
  /// than with proof of tampering: refused only in the strict mode.
  void unmet(String title, String detail) =>
      strict ? fail(title, detail) : skip(title, detail);

  Never fail(String title, String detail) {
    _add(title, CheckStatus.failed, detail);
    throw ConfidentialException(
      tr('The check failed: {0}. {1}', [title, detail]),
      report: report(),
    );
  }

  void require(
    bool ok,
    String title,
    String failDetail, [
    String okDetail = '',
  ]) {
    if (!ok) fail(title, failDetail);
    pass(title, okDetail);
  }

  /// Runs a parser or verifier over untrusted data: whatever it throws,
  /// including range and type errors, fails the step.
  T guard<T>(String title, T Function() body) {
    try {
      return body();
    } on ConfidentialException {
      rethrow;
    } catch (e) {
      fail(
        title,
        tr('The data is damaged or has an unexpected format ({0}).',
            [_reason(e)]),
      );
    }
  }

  /// Enough to find a changed format from a screenshot. Never quotes the data:
  /// a [FormatException] keeps it in `source`, not in `message`.
  static String _reason(Object error) {
    final text = switch (error) {
      FormatException(:final message) => message,
      TypeError() => '$error',
      _ => '${error.runtimeType}',
    }.replaceAll(RegExp(r'\s+'), ' ');
    return text.length > 120 ? '${text.substring(0, 120)}…' : text;
  }

  void hardware(String name) => _hardware.add(name);

  /// The enclave key that messages will be encrypted to.
  void enclaveKey(List<int> key) => _fingerprint = hex(sha256(key));

  AttestationReport report() => AttestationReport(
    mode: mode,
    modelId: modelId,
    checks: List.unmodifiable(_list),
    verifiedAt: now,
    hardware: _hardware.join(' + '),
    keyFingerprint: _fingerprint,
  );
}
