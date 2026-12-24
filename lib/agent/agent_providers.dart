import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/agent_state.dart';
import '../state/app_state.dart';
import 'mcp/mcp_hub.dart';
import 'sandbox/sandbox.dart';
import 'sandbox/unsupported_sandbox.dart';

/// Overridden in main() where there is an environment.
final sandboxProvider = Provider<Sandbox>((_) => UnsupportedSandbox());

/// Erases cookies and site data. Wired up together with the browser.
final clearBrowserDataProvider =
    Provider<Future<void> Function()>((_) => () async {});

final mcpHubProvider = Provider<McpHub>((ref) {
  final hub = McpHub(
    ref.watch(sandboxProvider),
    settings: () => ref.read(agentSettingsProvider.future),
    change: (f) => ref.read(agentSettingsProvider.notifier).change(f),
  );
  // The server list belongs to the encrypted settings: nothing runs on while
  // the app is locked. Listened through the container, because ref.listen is
  // paused while nothing listens to this provider.
  final lock = ref.container.listen(repositoryProvider, (_, repository) {
    if (repository == null) hub.disconnectAll();
  });
  ref.onDispose(() {
    lock.close();
    hub.dispose();
  });
  return hub;
});
