import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../agent/agent_providers.dart';
import '../../agent/mcp/mcp_hub.dart';
import '../../agent/sandbox/sandbox.dart';
import '../../core/tools.dart';
import '../../l10n/l10n.dart';
import '../../state/agent_state.dart';
import '../common/theme.dart';
import 'widgets.dart';

/// Adds or edits one MCP server.
class McpServerScreen extends ConsumerStatefulWidget {
  const McpServerScreen({super.key, this.server});
  final McpServerConfig? server;

  @override
  ConsumerState<McpServerScreen> createState() => _McpServerScreenState();
}

class _McpServerScreenState extends ConsumerState<McpServerScreen> {
  late final _name = TextEditingController(text: widget.server?.name);
  late final _command = TextEditingController(text: widget.server?.command);
  late final _initialEnv = [
    for (final e in (widget.server?.env ?? const {}).entries)
      '${e.key}=${e.value}',
  ].join('\n');
  late final _env = TextEditingController(text: _initialEnv);
  late final McpHub _hub = ref.read(mcpHubProvider);
  bool _closed = false;
  bool _checking = false;
  String? _error;
  String? _result;

  @override
  void dispose() {
    _name.dispose();
    _command.dispose();
    _env.dispose();
    super.dispose();
  }

  bool _dirty() =>
      !_closed &&
      (_name.text != (widget.server?.name ?? '') ||
          _command.text != (widget.server?.command ?? '') ||
          _env.text != _initialEnv);

  void _edited() => setState(() {
        _error = null;
        _result = null;
      });

  /// The fields as a server, or null with [_error] set.
  McpServerConfig? _read() {
    McpServerConfig? fail(String message) {
      setState(() => _error = message);
      return null;
    }

    final name = _name.text.trim(), command = _command.text.trim();
    if (name.isEmpty || command.isEmpty) {
      return fail(tr('Fill in the name and the command.'));
    }
    final env = <String, String>{};
    for (final line in _env.text.split('\n')) {
      if (line.trim().isEmpty) continue;
      final i = line.indexOf('=');
      if (i < 1) return fail(tr('Write each variable as NAME=value.'));
      env[line.substring(0, i).trim()] = line.substring(i + 1);
    }
    final config = McpServerConfig(
        name: name,
        command: command,
        env: env,
        enabled: widget.server?.enabled ?? true);
    if (McpHub.problem(config) != null) {
      return fail(tr('A name can have Latin letters, digits, “_” and “-”. '
          'Names of variables consist of Latin letters, digits and “_”.'));
    }
    return config;
  }

  Future<void> _save() async {
    final config = _read();
    if (config == null) return;
    final old = widget.server?.name;
    final nav = Navigator.of(context);
    final settings = await ref.read(agentSettingsProvider.future);
    if (!mounted) return;
    if (config.name != old &&
        settings.mcpServers.any((s) => s.name == config.name)) {
      setState(() => _error = tr('There is already a server with this name.'));
      return;
    }
    if (old != null) _hub.disconnect(old);
    await ref.read(agentSettingsProvider.notifier).change((s) {
      final list = [...s.mcpServers];
      final i = list.indexWhere((x) => x.name == old);
      i < 0 ? list.add(config) : list[i] = config;
      return s.copyWith(mcpServers: list);
    });
    _closed = true;
    nav.pop();
  }

  Future<void> _check() async {
    final config = _read();
    if (config == null) return;
    setState(() {
      _checking = true;
      _error = null;
      _result = null;
    });
    String? result, error;
    try {
      final tools = await _hub.check(config);
      result = tools.isEmpty
          ? tr('The server works, it has no tools.')
          : tr('The server works. Tools: {0}',
              [tools.map((t) => t.name).join(', ')]);
    } on McpException catch (e) {
      error = tr('It did not start.\n{0}', [e.message]);
    } on SandboxException catch (e) {
      error = e.message;
    }
    // A server that is not saved must not keep running.
    final saved = widget.server;
    if (saved == null || _dirty() || !saved.enabled) {
      _hub.disconnect(config.name);
    }
    if (!mounted) return;
    setState(() {
      _checking = false;
      _result = result;
      _error = error;
    });
  }

  Future<void> _delete() async {
    if (!await confirm(context,
        title: tr('Remove the server?'), action: tr('Delete'))) {
      return;
    }
    if (!mounted) return;
    final nav = Navigator.of(context);
    final name = widget.server!.name;
    _hub.disconnect(name);
    await ref.read(agentSettingsProvider.notifier).change((s) => s.copyWith(
        mcpServers: [
          for (final x in s.mcpServers)
            if (x.name != name) x,
        ]));
    _closed = true;
    nav.pop();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return UnsavedGuard(
      dirty: _dirty,
      child: GroupedPage(
        title: widget.server == null ? tr('New server') : tr('MCP server'),
        actions: [
          BarButton(
              icon: CupertinoIcons.check_mark,
              label: tr('Save'),
              onPressed: _save),
        ],
        children: [
          Section(header: tr('Name'), children: [
            SectionField(
                key: const ValueKey('mcpName'),
                controller: _name,
                placeholder: 'github',
                autocorrect: false,
                onChanged: (_) => _edited()),
          ]),
          Section(header: tr('Start command'), children: [
            SectionField(
                key: const ValueKey('mcpCommand'),
                controller: _command,
                placeholder: tr('npx -y package-name'),
                autocorrect: false,
                minLines: 1,
                maxLines: 6,
                keyboardType: TextInputType.multiline,
                onChanged: (_) => _edited()),
          ]),
          Section(
            header: tr('Environment variables'),
            footer: tr('One per line, for example TOKEN=value.'),
            children: [
              // Values are often keys: no learning by the keyboard.
              CupertinoTextField(
                key: const ValueKey('mcpEnv'),
                controller: _env,
                placeholder: tr('NAME=value'),
                minLines: 3,
                maxLines: 10,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                smartDashesType: SmartDashesType.disabled,
                smartQuotesType: SmartQuotesType.disabled,
                keyboardType: TextInputType.multiline,
                decoration: const BoxDecoration(),
                padding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 11),
                style: TextStyle(color: c.text, fontSize: 17),
                placeholderStyle:
                    TextStyle(color: c.secondaryText, fontSize: 17),
                onChanged: (_) => _edited(),
              ),
            ],
          ),
          if (_error != null) Note(_error!, error: true),
          if (_result != null) Note(_result!),
          Section(children: [
            Row2(
              title: tr('Check'),
              color: c.accent,
              trailing:
                  _checking ? const GlassProgressIndicator.circular() : null,
              onTap: _checking ? null : _check,
            ),
            if (widget.server != null)
              Row2(title: tr('Remove the server'), color: c.danger, onTap: _delete),
          ]),
        ],
      ),
    );
  }
}
