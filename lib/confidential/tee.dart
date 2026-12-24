/// `teeAttested`: the enclave is verified, the body travels over plain TLS.
library;

import 'package:http/http.dart' as http;

import '../core/models.dart';
import '../l10n/l10n.dart';
import 'crypto.dart';
import 'dstack.dart';
import 'session.dart';

class TeeSession extends Session {
  TeeSession._(super.report);

  static Future<TeeSession> attest(Env env, String modelId) async {
    final checks = env.checks(PrivacyMode.teeAttested, modelId);
    final nonce = randomBytes(32);
    final report = await fetchDstackReport(env, checks, modelId, nonce);

    final model = modelAttestation(report, checks);
    final gateway = report['gateway_attestation'];
    if (model == null && gateway == null) {
      checks.fail(tr('Reading the attestation'), tr('The report has no quotes in it.'));
    }
    if (gateway != null) {
      checks.scope = tr('Gateway: ');
      await checkDstackAttestation(
        env,
        checks,
        checks.guard(tr('Reading'), () => gateway as Map<String, dynamic>),
        nonce,
        gpu: false,
      );
      checks.scope = '';
    }
    if (model != null) {
      if (model['model_name'] case final name?) {
        checks.require(
          name == modelId,
          tr('The model in the report matches'),
          tr('The report was issued for another model.'),
        );
      }
      await checkDstackAttestation(env, checks, model, nonce);
    } else {
      checks.skip(
        tr('Attestation of the model’s node'),
        tr('The provider did not send it: only the gateway was checked.'),
      );
    }
    checks
      ..skip(
        tr('End-to-end encryption of the request body'),
        tr('The request body is NOT end-to-end encrypted: the chat goes '
            'over ordinary TLS, and everything that receives it sees the '
            'plain text.'),
      )
      ..skip(
        tr('The TLS connection is bound to the checked enclave'),
        tr('Not checked: there is no proof that the request reaches this '
            'very environment.'),
      );
    return TeeSession._(checks.report());
  }

  @override
  Future<http.StreamedResponse> send(Env env, ChatCall call) async {
    final response = await env.inner.send(call.outgoing(call.body));
    return passError(response) ?? response;
  }
}
