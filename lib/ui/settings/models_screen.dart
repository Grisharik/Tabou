import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../common/theme.dart';
import 'widgets.dart';

/// Chooses which models appear in the chat's model selector.
class ModelsScreen extends StatefulWidget {
  const ModelsScreen({
    super.key,
    required this.models,
    required this.onSave,
    this.missing = const {},
  });
  final List<ModelInfo> models;

  /// Ids kept from an earlier choice that the latest fetch did not return.
  final Set<String> missing;

  /// Persists the list; false when the provider form is incomplete.
  final Future<bool> Function(List<ModelInfo> models) onSave;

  @override
  State<ModelsScreen> createState() => _ModelsScreenState();
}

class _ModelsScreenState extends State<ModelsScreen> {
  late final List<ModelInfo> _models = [...widget.models];
  final _search = TextEditingController();
  final _manual = TextEditingController();
  bool _dirty = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // A fresh fetch is worth saving even before anything is toggled.
    _dirty = widget.missing.isNotEmpty;
  }

  @override
  void dispose() {
    _search.dispose();
    _manual.dispose();
    super.dispose();
  }

  List<ModelInfo> get _filtered {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return _models;
    return [
      for (final m in _models)
        if (m.id.toLowerCase().contains(q) ||
            m.label.toLowerCase().contains(q))
          m,
    ];
  }

  void _set(Set<String> ids, bool enabled) => setState(() {
        for (var i = 0; i < _models.length; i++) {
          if (ids.contains(_models[i].id)) {
            _models[i] = _models[i].copyWith(enabled: enabled);
          }
        }
        _dirty = true;
      });

  void _add() {
    final id = _manual.text.trim();
    if (id.isEmpty) return;
    setState(() {
      final i = _models.indexWhere((m) => m.id == id);
      if (i < 0) {
        _models.insert(0, ModelInfo(id: id, enabled: true));
      } else {
        _models[i] = _models[i].copyWith(enabled: true);
      }
      _manual.clear();
      _search.clear();
      _dirty = true;
    });
  }

  Future<void> _save() async {
    final nav = Navigator.of(context);
    if (await widget.onSave(_models)) {
      _dirty = false;
      nav.pop();
    } else if (mounted) {
      setState(() => _error = tr('Not saved: go back and fill in the '
          'provider’s name and address.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final shown = _filtered;
    final enabled = _models.where((m) => m.enabled).length;
    final ids = {for (final m in shown) m.id};
    return UnsavedGuard(
      dirty: () => _dirty,
      child: GroupedPage(
        title: tr('Models'),
        actions: [
          BarButton(
              icon: CupertinoIcons.check_mark,
              label: tr('Save'),
              onPressed: _save),
        ],
        slivers: [
          SliverList.list(children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: GlassSearchBar(
                controller: _search,
                placeholder: tr('Search models'),
                autocorrect: false,
                enableSuggestions: false,
                surfaceStyle: GlassSurfaceStyle.solid,
                color: cardColor(context),
                textStyle: TextStyle(color: c.text, fontSize: 17),
                clearButtonSemanticLabel: tr('Clear'),
                onChanged: (_) => setState(() {}),
              ),
            ),
            if (_error != null) Note(_error!, error: true),
            Section(children: [
              Row(children: [
                Expanded(
                  child: SectionField(
                    key: const ValueKey('manual'),
                    controller: _manual,
                    placeholder: tr('Model ID by hand'),
                    autocorrect: false,
                    onSubmitted: (_) => _add(),
                  ),
                ),
                Semantics(
                  container: true,
                  button: true,
                  label: tr('Add a model'),
                  onTap: _add,
                  excludeSemantics: true,
                  child: CupertinoButton(
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    onPressed: _add,
                    child:
                        Icon(CupertinoIcons.plus_circle, color: c.accent),
                  ),
                ),
              ]),
            ]),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                children: [
                  Text(tr('Enabled: {0} of {1}', [enabled, _models.length]),
                      style: TextStyle(color: c.secondaryText, fontSize: 13)),
                  Wrap(spacing: 4, children: [
                    for (final (label, value) in [
                      (tr('Enable all'), true),
                      (tr('Disable all'), false),
                    ])
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: const Size(44, 44),
                        onPressed:
                            shown.isEmpty ? null : () => _set(ids, value),
                        child: Text(label,
                            style: const TextStyle(fontSize: 13)),
                      ),
                  ]),
                ],
              ),
            ),
            if (shown.isEmpty)
              Note(_models.isEmpty
                  ? tr('The list is empty. Add a model by its ID.')
                  : tr('Nothing found.')),
          ]),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverList.builder(
              itemCount: shown.length,
              itemBuilder: (context, i) => _ModelRow(
                key: ValueKey(shown[i].id),
                model: shown[i],
                missing: widget.missing.contains(shown[i].id),
                first: i == 0,
                last: i == shown.length - 1,
                onChanged: (v) => _set({shown[i].id}, v),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModelRow extends StatelessWidget {
  const _ModelRow({
    super.key,
    required this.model,
    required this.missing,
    required this.first,
    required this.last,
    required this.onChanged,
  });
  final ModelInfo model;
  final bool missing, first, last;
  final ValueChanged<bool> onChanged;

  Widget _badge(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        decoration: BoxDecoration(
          border: Border.all(color: color.withValues(alpha: 0.5)),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(text, style: TextStyle(color: color, fontSize: 11)),
      );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const radius = Radius.circular(26);
    final badges = [
      if (model.supportsTee) _badge('TEE', c.secondaryText),
      if (model.supportsE2ee) _badge('E2EE', c.secondaryText),
      if (missing) _badge(tr('not in the list'), c.warning),
    ];
    return DecoratedBox(
      decoration: BoxDecoration(
        color: cardColor(context),
        borderRadius: BorderRadius.vertical(
            top: first ? radius : Radius.zero,
            bottom: last ? radius : Radius.zero),
      ),
      child: Column(children: [
        MergeSemantics(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Row(children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(model.label,
                        style: TextStyle(color: c.text, fontSize: 16)),
                    if (badges.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child:
                            Wrap(spacing: 6, runSpacing: 4, children: badges),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              GlassSwitch(
                value: model.enabled,
                onChanged: onChanged,
                useOwnLayer: true,
                activeColor: c.secure,
                semanticLabel: model.label,
              ),
            ]),
          ),
        ),
        if (!last)
          Divider(height: 0.5, thickness: 0.5, indent: 16, color: c.separator),
      ]),
    );
  }
}
