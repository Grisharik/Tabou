import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../core/contracts.dart';
import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../providers/providers.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import 'grok_account.dart';
import 'models_screen.dart';
import 'privacy_modes.dart';
import 'verify_screen.dart';
import 'widgets.dart';

class ProviderEditorScreen extends ConsumerStatefulWidget {
  const ProviderEditorScreen({
    super.key,
    required this.initial,
    this.isNew = false,
  });
  final ProviderConfig initial;
  final bool isNew;

  @override
  ConsumerState<ProviderEditorScreen> createState() =>
      _ProviderEditorScreenState();
}

class _ProviderEditorScreenState extends ConsumerState<ProviderEditorScreen> {
  late final _name = TextEditingController(text: widget.initial.name);
  late final _url = TextEditingController(text: widget.initial.baseUrl);
  late final _key = TextEditingController(text: widget.initial.apiKey);
  late ApiKind _kind = widget.initial.kind;
  late PrivacyMode _privacy = widget.initial.privacy;
  late List<ModelInfo> _models = widget.initial.models;
  late bool _isNew = widget.isNew;
  late final bool _grok = widget.initial.grokSubscription;
  late bool? _returnReasoning = widget.initial.returnReasoning;
  late String _saved = _snapshot();

  bool _fetching = false;
  bool _fetchFailed = false;
  bool _closed = false;
  String? _fetchError;
  String? _nameError;
  String? _urlError;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _key.dispose();
    super.dispose();
  }

  ProviderConfig _draft() {
    var url = _url.text.trim();
    if (url.isNotEmpty && validateBaseUrl(url) == null) {
      url = normalizeBaseUrl(url);
    }
    return ProviderConfig(
      id: widget.initial.id,
      name: _name.text.trim(),
      kind: _kind,
      baseUrl: url,
      apiKey: _key.text.trim(),
      privacy: _privacy,
      models: _models,
      grokSubscription: _grok,
      returnReasoning: _returnReasoning,
    );
  }

  String _snapshot() => jsonEncode(_draft().toJson());
  bool _dirty() => !_closed && _snapshot() != _saved;

  /// Shows field errors; true when the address can be used.
  bool _checkUrl() {
    setState(() => _urlError = validateBaseUrl(_url.text.trim()));
    return _urlError == null;
  }

  bool _validate() {
    setState(
      () => _nameError = _name.text.trim().isEmpty ? tr('Enter a name.') : null,
    );
    return _checkUrl() && _nameError == null;
  }

  void _changed([_]) => setState(() {
    _fetchError = null;
    _fetchFailed = false;
  });

  Future<void> _fetch() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (!_checkUrl()) return;
    setState(() {
      _fetching = true;
      _fetchError = null;
      _fetchFailed = false;
    });
    final draft = _draft();
    final controller = ref.read(providersProvider.notifier);
    List<ModelInfo>? fetched;
    String? error;
    try {
      fetched = await controller.fetchModels(draft);
    } on ProviderException catch (e) {
      error = e.message;
    } catch (_) {
      error = tr('Could not load the list of models.');
    }
    if (!mounted) return;
    // The form changed while loading: the answer belongs to other settings.
    final stale = jsonEncode(_draft().toJson()) != jsonEncode(draft.toJson());
    setState(() {
      _fetching = false;
      if (stale) return;
      _fetchError = error;
      _fetchFailed = error != null;
    });
    if (stale || fetched == null) return;
    final ids = {for (final m in fetched) m.id};
    final kept = [
      for (final m in draft.enabledModels)
        if (!ids.contains(m.id)) m,
    ];
    await _chooseModels(
      [...kept, ...fetched],
      missing: {for (final m in kept) m.id},
    );
  }

  Future<void> _chooseModels(
    List<ModelInfo> models, {
    Set<String> missing = const {},
  }) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await pushPage<void>(
      context,
      ModelsScreen(models: models, missing: missing, onSave: _saveWithModels),
    );
  }

  Future<bool> _saveWithModels(List<ModelInfo> models) async {
    _models = models;
    if (_name.text.trim().isEmpty) {
      _name.text = Uri.tryParse(_draft().baseUrl)?.host ?? tr('Provider');
    }
    return _persist();
  }

  Future<bool> _persist() async {
    if (!_validate()) return false;
    final draft = _draft();
    await ref.read(providersProvider.notifier).save(draft);
    if (!mounted) return false;
    setState(() {
      _url.text = draft.baseUrl;
      _saved = _snapshot();
      _isNew = false;
    });
    return true;
  }

  Future<void> _save() async {
    final nav = Navigator.of(context);
    if (await _persist()) {
      _closed = true;
      nav.pop();
    }
  }

  Future<void> _delete() async {
    if (!await confirm(
      context,
      title: tr('Delete the provider?'),
      message: tr('The settings and the API key will be deleted. The chats '
          'stay.'),
      action: tr('Delete'),
    )) {
      return;
    }
    if (!mounted) return;
    final nav = Navigator.of(context);
    await ref.read(providersProvider.notifier).delete(widget.initial.id);
    _closed = true;
    nav.pop();
  }

  String? get _presetNote => providerPresets
      .where((p) => p.baseUrl == widget.initial.baseUrl && p.kind == _kind)
      .map((p) => p.note)
      .where((n) => n.isNotEmpty)
      .firstOrNull;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final draft = _draft();
    final enabled = draft.enabledModels.length;
    return UnsavedGuard(
      dirty: _dirty,
      child: GroupedPage(
        title: _isNew ? tr('New provider') : tr('Provider'),
        actions: [
          BarButton(
            icon: CupertinoIcons.check_mark,
            label: tr('Save'),
            onPressed: _save,
          ),
        ],
        children: [
          Section(
            header: tr('Connection'),
            footer: _presetNote,
            children: [
              SectionField(
                key: const ValueKey('name'),
                controller: _name,
                placeholder: tr('Name'),
                onChanged: _changed,
              ),
              if (!_grok) ...[
                SectionField(
                  key: const ValueKey('url'),
                  controller: _url,
                  placeholder: tr('Base address, https://…/v1'),
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  onChanged: (v) {
                    _urlError = null;
                    _changed();
                  },
                ),
                SecretField(
                  key: const ValueKey('key'),
                  controller: _key,
                  placeholder: tr('API key'),
                  onChanged: _changed,
                ),
              ],
            ],
          ),
          if (_grok)
            GrokAccountSection(
              providerId: widget.initial.id,
              onSave: _persist,
              onSignedIn: _fetch,
            ),
          if (_nameError != null) Note(_nameError!, error: true),
          if (_urlError != null) Note(_urlError!, error: true),
          if (!_grok) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: GlassSegmentedControl(
                segments: const [
                  GlassSegment(label: 'OpenAI'),
                  GlassSegment(label: 'Claude'),
                ],
                height: 44,
                useOwnLayer: true,
                selectedTextStyle: TextStyle(
                  fontFamily: 'Allo',
                  color: c.text,
                  fontWeight: FontWeight.w600,
                ),
                unselectedTextStyle: TextStyle(
                  fontFamily: 'Allo',
                  color: c.secondaryText,
                ),
                selectedIndex: _kind == ApiKind.openai ? 0 : 1,
                onSegmentSelected: (i) {
                  _kind = i == 0 ? ApiKind.openai : ApiKind.anthropic;
                  // Confidential modes only exist for the OpenAI wire format.
                  if (_kind == ApiKind.anthropic) {
                    _privacy = PrivacyMode.standard;
                  }
                  _changed();
                },
              ),
            ),
            if (_kind == ApiKind.openai)
              Section(
                header: tr('Protection mode'),
                children: [
                  for (final mode in PrivacyMode.values)
                    Row2(
                      title: privacyModeText[mode]!.$1,
                      subtitle: privacyModeText[mode]!.$2,
                      selected: _privacy == mode,
                      onTap: () {
                        _privacy = mode;
                        _changed();
                      },
                    ),
                ],
              )
            else
              Note(privacyModeText[PrivacyMode.standard]!.$2),
            if (draft.canReturnReasoning)
              Section(
                header: tr('Reasoning'),
                footer: tr('Every request carries the model’s reasoning from '
                    'its earlier replies, which uses more tokens. DeepSeek '
                    'requires this in chats with tools; some other servers '
                    'reject it.'),
                children: [
                  MergeSemantics(
                    child: Row2(
                      title: tr('Return reasoning'),
                      trailing: GlassSwitch(
                        key: const ValueKey('returnReasoning'),
                        value: draft.returnsReasoning,
                        activeColor: c.secure,
                        onChanged: (v) {
                          _returnReasoning = v;
                          _changed();
                        },
                      ),
                    ),
                  ),
                ],
              ),
          ],
          Section(
            header: tr('Models'),
            children: [
              Row2(
                title: _fetching ? tr('Loading…') : tr('Load models'),
                color: c.accent,
                trailing: _fetching ? const CupertinoActivityIndicator() : null,
                onTap: _fetching ? null : _fetch,
              ),
              Row2(
                title: tr('Chosen models'),
                chevron: true,
                trailing: Text(
                  '$enabled',
                  style: TextStyle(color: c.secondaryText, fontSize: 17),
                ),
                onTap: () => _chooseModels(_models),
              ),
            ],
          ),
          if (_fetchError != null) Note(_fetchError!, error: true),
          if (_fetchFailed)
            Note(
              tr('If the server has no list of models, add an ID by hand '
                  'in “Chosen models”.'),
            ),
          if (draft.privacy.isConfidential)
            Section(
              children: [
                Row2(
                  title: tr('Check the protection'),
                  chevron: true,
                  onTap: () {
                    if (!_checkUrl()) return;
                    FocusManager.instance.primaryFocus?.unfocus();
                    pushPage<void>(context, VerifyScreen(provider: _draft()));
                  },
                ),
              ],
            ),
          if (!_isNew)
            Section(
              children: [
                Row2(
                  title: tr('Delete the provider'),
                  color: c.danger,
                  onTap: _delete,
                ),
              ],
            ),
        ],
      ),
    );
  }
}
