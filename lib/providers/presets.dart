import '../core/models.dart';
import '../l10n/l10n.dart';

class ProviderPreset {
  const ProviderPreset({
    required this.name,
    required this.kind,
    required this.baseUrl,
    this.privacy = PrivacyMode.standard,
    this.needsKey = true,
    this.grokSubscription = false,
    this.note = '',
  });
  final String name;
  final ApiKind kind;

  /// Empty for the custom presets.
  final String baseUrl;
  final PrivacyMode privacy;
  final bool needsKey;
  final bool grokSubscription;

  /// Short, in the language of the app.
  final String note;
}

/// The only server that may see the tokens of a Grok subscription.
const grokBaseUrl = 'https://api.x.ai/v1';

List<ProviderPreset> get providerPresets => <ProviderPreset>[
  ProviderPreset(
    name: 'OpenAI',
    kind: ApiKind.openai,
    baseUrl: 'https://api.openai.com/v1',
    note: tr('The provider sees the chat'),
  ),
  ProviderPreset(
    name: 'Anthropic (Claude)',
    kind: ApiKind.anthropic,
    baseUrl: 'https://api.anthropic.com/v1',
    note: tr('The provider sees the chat'),
  ),
  ProviderPreset(
    name: tr('Grok Build (subscription)'),
    kind: ApiKind.openai,
    baseUrl: grokBaseUrl,
    needsKey: false,
    grokSubscription: true,
    note: tr('Sign in with SuperGrok or X Premium, no key needed'),
  ),
  ProviderPreset(
    name: 'OpenRouter',
    kind: ApiKind.openai,
    baseUrl: 'https://openrouter.ai/api/v1',
    note: tr('A middleman: it and the model’s host see the chat'),
  ),
  ProviderPreset(
    name: 'Ollama',
    kind: ApiKind.openai,
    baseUrl: 'http://localhost:11434/v1',
    needsKey: false,
    note: tr('Models on your computer'),
  ),
  ProviderPreset(
    name: 'LM Studio',
    kind: ApiKind.openai,
    baseUrl: 'http://localhost:1234/v1',
    needsKey: false,
    note: tr('Models on your computer'),
  ),
  ProviderPreset(
    name: 'Venice E2EE',
    kind: ApiKind.openai,
    baseUrl: 'https://api.venice.ai/api/v1',
    privacy: PrivacyMode.veniceE2ee,
    note: tr('End-to-end encryption, only models with E2EE'),
  ),
  ProviderPreset(
    name: 'NEAR AI Cloud E2EE',
    kind: ApiKind.openai,
    baseUrl: 'https://cloud-api.near.ai/v1',
    privacy: PrivacyMode.nearE2ee,
    note: tr('End-to-end encryption up to the protected environment (TEE)'),
  ),
  ProviderPreset(
    name: 'Tinfoil',
    kind: ApiKind.openai,
    baseUrl: 'https://inference.tinfoil.sh/v1',
    privacy: PrivacyMode.tinfoilE2ee,
    note: tr('Encryption up to an attested enclave'),
  ),
  ProviderPreset(
    name: 'Enclave42',
    kind: ApiKind.openai,
    baseUrl: 'https://api.enclave42.com/v1',
    privacy: PrivacyMode.enclave42E2ee,
    note: tr('End-to-end encryption, only models with TEE'),
  ),
  ProviderPreset(
    name: 'Prem',
    kind: ApiKind.openai,
    baseUrl: 'https://gateway.prem.io/rvenc',
    privacy: PrivacyMode.premE2ee,
    note: tr('End-to-end encryption, the enclave does not confirm the key'),
  ),
  ProviderPreset(
    name: tr('Custom (OpenAI-compatible)'),
    kind: ApiKind.openai,
    baseUrl: '',
    needsKey: false,
    note: tr('Any server with /chat/completions'),
  ),
  ProviderPreset(
    name: tr('Custom (Claude-compatible)'),
    kind: ApiKind.anthropic,
    baseUrl: '',
    needsKey: false,
    note: tr('Any server with /messages'),
  ),
];
