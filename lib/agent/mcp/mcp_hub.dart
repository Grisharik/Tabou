import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/tools.dart';
import '../sandbox/sandbox.dart';
import 'mcp_connection.dart';

export 'mcp_connection.dart' show McpException, McpTool, McpTimeouts;

enum McpState { disabled, idle, connecting, connected, failed }

class McpServerStatus {
  const McpServerStatus(this.config, this.state,
      {this.tools, this.error = ''});
  final McpServerConfig config;
  final McpState state;

  /// From the last connection, null when there was none.
  final List<McpTool>? tools;
  final String error;
}

class _Session {
  _Session(this.connection);
  final McpConnection connection;
  late final Future<List<McpTool>> ready;
  List<McpTool>? tools;
  String error = '';
}

final _name = RegExp(r'^[A-Za-z0-9_-]{1,64}$');
final _variable = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');

/// The configured MCP servers and the running connections to them.
/// Connections are opened on demand and kept until [disconnectAll].
class McpHub extends ChangeNotifier {
  McpHub(
    this.sandbox, {
    required this._settings,
    required this._change,
    this.timeouts = const McpTimeouts(),
  });

  final Sandbox sandbox;
  final McpTimeouts timeouts;
  final Future<AgentSettings> Function() _settings;
  final Future<void> Function(AgentSettings Function(AgentSettings)) _change;
  final _sessions = <String, _Session>{};
  var _disposed = false;

  /// Why [config] cannot be used, in English, or null.
  static String? problem(McpServerConfig config) {
    if (!_name.hasMatch(config.name)) {
      return 'The name may hold latin letters, digits, "_" and "-".';
    }
    if (config.command.trim().isEmpty) return 'The command is empty.';
    for (final key in config.env.keys) {
      if (!_variable.hasMatch(key)) return 'Bad variable name "$key".';
    }
    return null;
  }

  Future<List<McpServerConfig>> configs() async =>
      (await _settings()).mcpServers;

  Future<List<McpServerStatus>> servers() async =>
      [for (final c in await configs()) statusOf(c)];

  McpServerStatus statusOf(McpServerConfig config) {
    if (!config.enabled) return McpServerStatus(config, McpState.disabled);
    final session = _sessions[config.name];
    if (session == null || !_same(session.connection.config, config)) {
      return McpServerStatus(config, McpState.idle);
    }
    final state = session.error.isNotEmpty
        ? McpState.failed
        : session.tools == null
            ? McpState.connecting
            : session.connection.isAlive
                ? McpState.connected
                : McpState.idle;
    return McpServerStatus(config, state,
        tools: session.tools, error: session.error);
  }

  static bool _same(McpServerConfig a, McpServerConfig b) =>
      a.command == b.command && mapEquals(a.env, b.env);

  Future<McpServerConfig?> _find(String name) async =>
      (await configs()).where((c) => c.name == name).firstOrNull;

  Future<McpServerConfig> _usable(String name) async {
    final config = await _find(name);
    if (config == null) {
      throw McpException('There is no MCP server "$name".');
    }
    if (!config.enabled) {
      disconnect(name);
      throw McpException('The user has turned the server "$name" off.');
    }
    return config;
  }

  /// The running session for [config], started when there is none.
  Future<_Session> _open(McpServerConfig config,
      {Future<void>? cancelled}) async {
    if (_disposed) throw const McpException('The connection was closed.');
    var session = _sessions[config.name];
    if (session != null &&
        _same(session.connection.config, config) &&
        session.error.isEmpty &&
        (session.tools == null || session.connection.isAlive)) {
      await session.ready;
      return session;
    }
    session?.connection.close();
    session = _sessions[config.name] =
        _Session(McpConnection(sandbox, config, timeouts: timeouts));
    session.ready = _start(session, cancelled);
    _changed();
    await session.ready;
    return session;
  }

  Future<List<McpTool>> _start(
      _Session session, Future<void>? cancelled) async {
    final connection = session.connection;
    connection.onExit = _changed;
    try {
      await connection.connect(cancelled: cancelled);
      return session.tools =
          await connection.listTools(cancelled: cancelled);
    } catch (e) {
      session.error = '$e';
      connection.close();
      rethrow;
    } finally {
      _changed();
    }
  }

  /// Starts [config] and saves it only if it answers. Replaces a server of the
  /// same name unless the user has turned that one off.
  Future<List<McpTool>> add(McpServerConfig config,
      {Future<void>? cancelled}) async {
    if (problem(config) case final p?) throw McpException(p);
    if ((await _find(config.name))?.enabled == false) {
      throw McpException('The user has turned the server "${config.name}" '
          'off; choose another name.');
    }
    final List<McpTool> tools;
    try {
      tools = (await _open(config, cancelled: cancelled)).tools!;
    } catch (_) {
      _sessions.remove(config.name);
      _changed();
      rethrow;
    }
    await _change((s) => s.copyWith(mcpServers: [
          for (final c in s.mcpServers)
            if (c.name != config.name) c,
          config,
        ]));
    _changed();
    return tools;
  }

  Future<void> remove(String name) async {
    if (await _find(name) == null) {
      throw McpException('There is no MCP server "$name".');
    }
    disconnect(name);
    await _change((s) => s.copyWith(mcpServers: [
          for (final c in s.mcpServers)
            if (c.name != name) c,
        ]));
    _changed();
  }

  Future<List<McpTool>> tools(String name, {Future<void>? cancelled}) async {
    final session =
        await _open(await _usable(name), cancelled: cancelled);
    return session.tools!;
  }

  Future<Map<String, Object?>> call(
      String name, String tool, Map<String, Object?> arguments,
      {Future<void>? cancelled}) async {
    final session =
        await _open(await _usable(name), cancelled: cancelled);
    return session.connection
        .callTool(tool, arguments, cancelled: cancelled);
  }

  /// Restarts the server, for the settings page.
  Future<List<McpTool>> check(McpServerConfig config) async {
    if (problem(config) case final p?) throw McpException(p);
    disconnect(config.name);
    return (await _open(config)).tools!;
  }

  void disconnect(String name) {
    _sessions.remove(name)?.connection.close();
    _changed();
  }

  void disconnectAll() {
    for (final s in _sessions.values) {
      s.connection.close();
    }
    _sessions.clear();
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    disconnectAll();
    _disposed = true;
    super.dispose();
  }
}
