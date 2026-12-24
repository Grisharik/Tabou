import '../../core/models.dart';
import '../../l10n/l10n.dart';

/// Short name and one honest sentence per protection mode.
Map<PrivacyMode, (String, String)> get privacyModeText => <PrivacyMode, (String, String)>{
  PrivacyMode.standard: (tr('Standard'), tr('The provider sees the text of '
      'messages.')),
  PrivacyMode.teeAttested: (
    tr('TEE with attestation'),
    tr('The enclave is checked before sending; the text goes to it over '
        'TLS, but without end-to-end encryption.')
  ),
  PrivacyMode.veniceE2ee: (
    'Venice E2EE',
    tr('Every message is encrypted on the device for the key of the Venice '
        'enclave.')
  ),
  PrivacyMode.nearE2ee: (
    'NEAR E2EE',
    tr('The whole request is encrypted on the device for the key of the '
        'NEAR AI enclave.')
  ),
  PrivacyMode.tinfoilE2ee: (
    'Tinfoil E2EE',
    tr('The bodies of the request and the reply are encrypted for the '
        'checked Tinfoil enclave.')
  ),
  PrivacyMode.enclave42E2ee: (
    'Enclave42 E2EE',
    tr('The whole request is encrypted on the device for the key of the '
        'enclave. Only for models marked TEE.')
  ),
  PrivacyMode.premE2ee: (
    'Prem E2EE',
    tr('The whole request is encrypted on the device, and the model’s '
        'enclave is checked. But Prem does not prove that the encryption key '
        'belongs to the enclave.')
  ),
};
