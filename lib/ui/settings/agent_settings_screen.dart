import 'dart:async';
import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../agent/agent_providers.dart';
import '../../agent/mcp/mcp_hub.dart';
import '../../agent/mcp/process_util.dart';
import '../../agent/sandbox/sandbox.dart';
import '../../core/tools.dart';
import '../../l10n/l10n.dart';
import '../../state/agent_state.dart';
import '../common/theme.dart';
import 'background_section.dart';
import 'instructions_screen.dart';
import 'mcp_server_screen.dart';
import 'widgets.dart';

/// The environment, MCP servers, rules for the model and the browser.
class AgentSettingsScreen extends ConsumerWidget {
  const AgentSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(agentSettingsProvider).value;
    return GroupedPage(
      title: tr('Environment and tools'),
      children: [
        const _Environment(),
        if (settings != null) ...[
          _Servers(settings),
          _Rules(settings),
          _Browser(settings),
          const BackgroundSection(),
        ],
      ],
    );
  }
}

String formatSize(int bytes) {
  final gb = bytes / (1 << 30);
  if (gb >= 1) return tr('{0} GB', [decimal(gb)]);
  return tr('{0} MB', [(bytes / (1 << 20)).ceil()]);
}

// ------------------------------------------------------------- environment

class _Environment extends ConsumerStatefulWidget {
  const _Environment();

  @override
  ConsumerState<_Environment> createState() => _EnvironmentState();
}

class _EnvironmentState extends ConsumerState<_Environment> {
  late final Sandbox _sandbox = ref.read(sandboxProvider);
  late final AppLifecycleListener _lifecycle;
  String? _error;
  String? _checkResult;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    // Coming back from the system installer changes the state.
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _refresh() => _do(_sandbox.refresh);

  Future<void> _do(Future<void> Function() action) async {
    if (!mounted) return;
    setState(() => _error = null);
    try {
      await action();
    } on SandboxException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _checkResult = null;
    });
    await _do(() async {
      final r = await collect(
          _sandbox,
          '. /etc/os-release && echo "\$PRETTY_NAME" && '
          'echo "${tr('Processor')}: \$(uname -m)" && '
          'echo "${tr('User')}: \$(id -un)"',
          timeout: const Duration(seconds: 60));
      final text = utf8.decode(r.stdout, allowMalformed: true).trim();
      _checkResult = r.exitCode == 0
          ? tr('The environment responds.\n{0}', [text])
          : tr('The command failed, code {0}.\n{1}',
              [r.exitCode, r.stderr.trim()]);
    });
    if (mounted) setState(() => _checking = false);
  }

  Future<void> _remove() async {
    if (!await confirm(context,
        title: tr('Remove the environment?'),
        message: tr('Ubuntu and everything in it will be deleted.'),
        action: tr('Delete'))) {
      return;
    }
    if (!mounted) return;
    setState(() => _checkResult = null);
    ref.read(mcpHubProvider).disconnectAll();
    await _do(_sandbox.remove);
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: _sandbox.status,
        builder: (context, status, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Section(
              header: tr('Environment'),
              footer: status.phase == SandboxPhase.unsupported
                  ? null
                  : tr('Root rights exist only inside the environment. '
                      'Docker and systemd do not work in it. Programs in the '
                      'environment can use the internet and the local '
                      'network.'),
              children: _rows(context, status),
            ),
            if (_checkResult != null) Note(_checkResult!),
            if (_error != null) Note(_error!, error: true),
          ],
        ),
      );

  List<Widget> _rows(BuildContext context, SandboxStatus status) {
    final c = context.colors;
    Widget action(String title, VoidCallback? onTap, {Color? color}) =>
        Row2(title: title, color: color ?? c.accent, onTap: onTap);
    final remove = action(tr('Remove the environment'), _remove, color: c.danger);
    return switch (status.phase) {
      SandboxPhase.unsupported => [
          Row2(
            title: tr('Not available on this device'),
            subtitle: tr('The environment works only on Android phones '
                'with a 64-bit ARM processor.'),
          ),
        ],
      SandboxPhase.appMissing => [
          Row2(
            title: tr('The “Tabou Environment” app is needed'),
            subtitle: [
              tr('It is a small separate app where Ubuntu for the model '
                  'lives. This way its commands cannot reach your chats and '
                  'keys.'),
              if (status.message.isNotEmpty) status.message,
            ].join('\n'),
          ),
          action(tr('Install the app'), () => _do(_sandbox.installApp)),
        ],
      SandboxPhase.notInstalled => [
          Row2(
            title: tr('Ubuntu is not installed'),
            subtitle: tr('It needs about 1 GB of free space and a download '
                'of about 200 MB.'),
          ),
          action(tr('Install Ubuntu'), () => _do(_sandbox.install)),
        ],
      SandboxPhase.installing => [
          Row2(
            title: tr('Installing'),
            subtitle: status.message.isEmpty ? null : status.message,
            trailing: status.progress == null
                ? const GlassProgressIndicator.circular()
                : Text('${(status.progress! * 100).floor()}%',
                    style: TextStyle(color: c.secondaryText, fontSize: 15)),
          ),
          if (status.progress case final progress?)
            Padding(
              padding: const EdgeInsets.all(16),
              child: GlassProgressIndicator.linear(value: progress),
            ),
        ],
      SandboxPhase.ready => [
          Row2(
            title: tr('Ubuntu is installed'),
            subtitle: status.sizeBytes == null
                ? null
                : tr('Takes up {0}', [formatSize(status.sizeBytes!)]),
          ),
          Row2(
            title: tr('Check'),
            color: c.accent,
            trailing:
                _checking ? const GlassProgressIndicator.circular() : null,
            onTap: _checking ? null : _check,
          ),
          remove,
        ],
      SandboxPhase.failed => [
          Row2(
            title: tr('Something went wrong'),
            subtitle: status.message.isEmpty ? null : status.message,
          ),
          action(tr('Check again'), _refresh),
          action(tr('Install Ubuntu again'), () => _do(_sandbox.install)),
          remove,
        ],
    };
  }
}

// ------------------------------------------------------------------ servers

class _Servers extends ConsumerWidget {
  const _Servers(this.settings);
  final AgentSettings settings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hub = ref.watch(mcpHubProvider);
    final c = context.colors;
    return ListenableBuilder(
      listenable: hub,
      builder: (context, _) => Section(
        header: tr('MCP servers'),
        footer: tr('More tools for the model. The servers run inside the '
            'environment.'),
        children: [
          for (final server in settings.mcpServers)
            MergeSemantics(
              key: ValueKey('mcp-${server.name}'),
              child: Row2(
                title: server.name,
                subtitle: _state(hub.statusOf(server)),
                onTap: () => pushPage<void>(
                    context, McpServerScreen(server: server)),
                trailing: GlassSwitch(
                  value: server.enabled,
                  activeColor: c.secure,
                  onChanged: (enabled) {
                    if (!enabled) hub.disconnect(server.name);
                    ref.read(agentSettingsProvider.notifier).change((s) =>
                        s.copyWith(mcpServers: [
                          for (final x in s.mcpServers)
                            x.name == server.name
                                ? x.copyWith(enabled: enabled)
                                : x,
                        ]));
                  },
                ),
              ),
            ),
          Row2(
            title: tr('Add a server'),
            color: c.accent,
            onTap: () => pushPage<void>(context, const McpServerScreen()),
          ),
        ],
      ),
    );
  }

  static String _state(McpServerStatus status) {
    final count = status.tools?.length;
    return switch (status.state) {
      McpState.disabled => tr('Turned off'),
      McpState.connecting => tr('Connecting'),
      McpState.failed => tr('Error at start'),
      McpState.connected => tr('Connected, tools: {0}', [count ?? 0]),
      McpState.idle => count == null
          ? tr('Starts at the first use')
          : tr('Stopped, tools: {0}', [count]),
    };
  }
}

// -------------------------------------------------------------------- rules

Map<RuleKey, (String, String)> get _ruleTexts => {
  RuleKey.command: (tr('Commands'), tr('Running programs in Ubuntu')),
  RuleKey.file: (tr('Files'), tr('Reading and changing files in Ubuntu')),
  RuleKey.openSite: (tr('Opening websites'), tr('Going to an address in the '
      'browser')),
  RuleKey.pageAction: (
    tr('Actions on pages'),
    tr('Taps, typing, sending forms')
  ),
  RuleKey.mcpCall: (tr('MCP calls'), tr('Tools of the connected servers')),
  RuleKey.mcpSetup: (tr('MCP setup'), tr('Adding and removing servers')),
};

Map<RuleKey, String> get _warnings => {
  RuleKey.command: tr('The model will run any command without asking. '
      'Commands can use the internet.'),
  RuleKey.pageAction: tr('The model will be able to send forms and act on '
      'websites where you are signed in, without asking.'),
};

Map<RuleChoice, String> get _choices => {
  RuleChoice.allow: tr('Always'),
  RuleChoice.ask: tr('Ask'),
  RuleChoice.deny: tr('Never'),
};

class _Rules extends ConsumerWidget {
  const _Rules(this.settings);
  final AgentSettings settings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final instructions = settings.instructions.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Section(
          header: tr('Permissions'),
          children: [
            for (final key in RuleKey.values)
              Padding(
                key: ValueKey('rule-${key.name}'),
                padding: const EdgeInsets.fromLTRB(16, 11, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(_ruleTexts[key]!.$1,
                        style: TextStyle(color: c.text, fontSize: 17)),
                    Text(_ruleTexts[key]!.$2,
                        style:
                            TextStyle(color: c.secondaryText, fontSize: 13)),
                    const SizedBox(height: 8),
                    GlassSegmentedControl(
                      height: 44,
                      segments: [
                        for (final label in _choices.values)
                          GlassSegment(label: label),
                      ],
                      selectedIndex: settings.rule(key).index,
                      selectedTextStyle: TextStyle(
                          fontFamily: 'Allo', color: c.text, fontSize: 14),
                      unselectedTextStyle: TextStyle(
                          fontFamily: 'Allo',
                          color: c.secondaryText,
                          fontSize: 14),
                      onSegmentSelected: (i) => ref
                          .read(agentSettingsProvider.notifier)
                          .change((s) => s.copyWith(rules: {
                                ...s.rules,
                                key: RuleChoice.values[i],
                              })),
                    ),
                    if (settings.rule(key) == RuleChoice.allow)
                      if (_warnings[key] case final warning?)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Semantics(
                            liveRegion: true,
                            child: Text(warning,
                                style: TextStyle(
                                    color: c.warning, fontSize: 13)),
                          ),
                        ),
                  ],
                ),
              ),
          ],
        ),
        Section(children: [
          Row2(
            title: tr('Rules for the model'),
            subtitle: instructions.isEmpty
                ? tr('Not set')
                : instructions
                    .replaceAll('\n', ' ')
                    .characters
                    .take(60)
                    .string,
            chevron: true,
            onTap: () => pushPage<void>(context,
                InstructionsScreen(initial: settings.instructions)),
          ),
        ]),
      ],
    );
  }
}

// ------------------------------------------------------------------ browser

class _Browser extends ConsumerStatefulWidget {
  const _Browser(this.settings);
  final AgentSettings settings;

  @override
  ConsumerState<_Browser> createState() => _BrowserState();
}

class _BrowserState extends ConsumerState<_Browser> {
  String? _note;
  bool _failed = false;

  Future<void> _clear() async {
    if (!await confirm(context,
        title: tr('Clear the browser data?'),
        message: tr('Websites will forget your sign-ins and settings.'),
        action: tr('Clear'))) {
      return;
    }
    if (!mounted) return;
    var failed = false;
    try {
      await ref.read(clearBrowserDataProvider)();
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _failed = failed;
      _note = failed
          ? tr('Could not clear the browser data.')
          : tr('The browser data is cleared.');
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Section(
          header: tr('Browser'),
          footer: tr('If remembering is off, website data is erased when '
              'the app locks and when it starts.'),
          children: [
            MergeSemantics(
              child: Row2(
                title: tr('Remember sign-ins on websites'),
                trailing: GlassSwitch(
                  value: widget.settings.keepBrowserData,
                  activeColor: c.secure,
                  onChanged: (v) => ref
                      .read(agentSettingsProvider.notifier)
                      .change((s) => s.copyWith(keepBrowserData: v)),
                ),
              ),
            ),
            Row2(
                title: tr('Clear the browser data'),
                color: c.danger,
                onTap: _clear),
          ],
        ),
        if (_note != null) Note(_note!, error: _failed),
      ],
    );
  }
}
