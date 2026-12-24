import 'dart:async';
import 'dart:convert';

import '../../core/tools.dart';
import '../sandbox/sandbox.dart';
import 'process_util.dart';

/// A failure of an MCP server or of the talk with it. [message] is English.
class McpException implements Exception {
  const McpException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A JSON-RPC error answer.
class _RpcError extends McpException {
  _RpcError(this.code, this.data, String text)
      : super('Server error $code: $text');
  final Object? code;
  final Object? data;
}

class McpTool {
  const McpTool(
      {required this.name, this.description = '', this.schema = const {}});
  final String name;
  final String description;
  final Map<String, Object?> schema;
}

class McpTimeouts {
  const McpTimeouts({
    this.probe = const Duration(seconds: 5),
    this.start = const Duration(minutes: 2),
    this.list = const Duration(seconds: 60),
    this.call = const Duration(minutes: 10),
  });

  /// How long to wait for `server/discover` before trying `initialize` too.
  final Duration probe;

  /// For the first answer: `npx` may have to download the server.
  final Duration start;
  final Duration list;
  final Duration call;
}

/// One server process spoken to over stdio, in the 2026-07-28 protocol (no
/// handshake, metadata on every request) or the older `initialize` one.
class McpConnection {
  McpConnection(this.sandbox, this.config,
      {this.timeouts = const McpTimeouts()});

  static const modernVersion = '2026-07-28';
  static const legacyVersions = [
    '2025-11-25',
    '2025-06-18',
    '2025-03-26',
    '2024-11-05',
  ];
  static const _client = {'name': 'mcp-client', 'version': '1.0'};

  final Sandbox sandbox;
  final McpServerConfig config;
  final McpTimeouts timeouts;

  _Pipe? _pipe;
  var _closed = false;
  var _modern = false;
  var _hasTools = false;

  bool get isModern => _modern;
  bool get isAlive => !_closed && !(_pipe?.dead ?? true);

  /// Called when the process ends by itself.
  void Function()? onExit;

  Future<void> connect({Future<void>? cancelled}) async {
    var stopped = false;
    var connecting = true;
    // Stopping a run later must not take a server that is already up.
    unawaited(cancelled?.then((_) {
      if (!connecting) return;
      stopped = true;
      close();
    }));
    try {
      await _negotiate();
    } catch (_) {
      close();
      if (stopped) throw const McpException('Stopped by the user.');
      rethrow;
    } finally {
      connecting = false;
    }
  }

  Future<_Pipe> _spawn() async {
    if (_closed) throw const McpException('The connection was closed.');
    _pipe?.close();
    final process = await sandbox.start(config.command, env: config.env);
    final pipe = _Pipe(process, this);
    if (_closed) {
      pipe.close();
      throw const McpException('The connection was closed.');
    }
    return _pipe = pipe;
  }

  Map<String, Object?> get _meta => const {
        'io.modelcontextprotocol/protocolVersion': modernVersion,
        'io.modelcontextprotocol/clientInfo': _client,
        'io.modelcontextprotocol/clientCapabilities': <String, Object?>{},
      };

  Future<void> _negotiate() async {
    var pipe = await _spawn();
    final probe = pipe.request('server/discover', {'_meta': _meta},
        timeout: timeouts.start);
    Map<String, Object?>? discovered;
    try {
      discovered = await probe.result.timeout(timeouts.probe);
    } on TimeoutException {
      // Silent: either a legacy server or one that is slow to start. Ask the
      // old way too and take whichever is answered.
      return _race(pipe, probe);
    } on _RpcError catch (e) {
      if (e.code == -32022) {
        final data = e.data;
        final supported = data is Map ? data['supported'] : null;
        if (supported is! List || !supported.any(legacyVersions.contains)) {
          throw McpException('The server supports none of our protocol '
              'versions: $supported');
        }
      } else if (e.code == -32021 || e.code == -32020) {
        rethrow;
      }
    } on McpException {
      if (!pipe.dead) rethrow;
      // Some servers die on a request before initialize.
      pipe = await _spawn();
    }
    if (discovered != null && _useModern(discovered)) return;
    await _initialize(pipe);
  }

  Future<void> _race(_Pipe pipe, _Request probe) async {
    final modern = probe.result.then((r) {
      if (!_useModern(r)) {
        throw const McpException('No common protocol version.');
      }
      return true;
    });
    final legacy = _initialize(pipe).then((_) => false);
    final winner = Completer<bool>();
    var failures = 0;
    for (final f in [modern, legacy]) {
      unawaited(f.then((v) {
        if (!winner.isCompleted) winner.complete(v);
      }, onError: (Object e, StackTrace s) {
        if (++failures == 2) winner.completeError(e, s);
      }));
    }
    try {
      if (!await winner.future) {
        _modern = false;
        pipe.forget(probe.id);
      }
    } on McpException {
      if (!pipe.dead || _closed) rethrow;
      await _initialize(await _spawn());
    }
  }

  bool _useModern(Map<String, Object?> discover) {
    final versions = discover['supportedVersions'];
    if (versions is! List) return false;
    if (!versions.contains(modernVersion)) {
      if (versions.any(legacyVersions.contains)) return false;
      throw McpException('The server supports none of our protocol versions: '
          '$versions');
    }
    _modern = true;
    _setCapabilities(discover['capabilities']);
    return true;
  }

  void _setCapabilities(Object? capabilities) =>
      _hasTools = capabilities is Map && capabilities['tools'] != null;

  Future<void> _initialize(_Pipe pipe) async {
    final request = pipe.request(
        'initialize',
        {
          'protocolVersion': legacyVersions.first,
          'capabilities': <String, Object?>{},
          'clientInfo': _client,
        },
        timeout: timeouts.start,
        // The old protocol forbids cancelling initialize.
        cancellable: false);
    final result = await request.result;
    if (_modern) return;
    _setCapabilities(result['capabilities']);
    pipe.send({'jsonrpc': '2.0', 'method': 'notifications/initialized'});
  }

  Future<Map<String, Object?>> _request(
      String method, Map<String, Object?> params,
      {required Duration timeout, Future<void>? cancelled}) async {
    final pipe = _pipe;
    if (pipe == null || !isAlive) {
      throw McpException('The server is not running.${pipe?.tail ?? ''}');
    }
    final result = await pipe
        .request(method, {...params, if (_modern) '_meta': _meta},
            timeout: timeout, cancelled: cancelled)
        .result;
    switch (result['resultType']) {
      case null || 'complete':
        return result;
      case 'input_required':
        throw const McpException('The server asked for more input from the '
            'user, which is not supported.');
      case final other:
        throw McpException('Unknown result type "$other".');
    }
  }

  Future<List<McpTool>> listTools({Future<void>? cancelled}) async {
    if (!_hasTools) return const [];
    final tools = <McpTool>[];
    Object? cursor;
    // The page limit guards against a server that repeats its cursor for ever.
    for (var page = 0; page < 50; page++) {
      final result = await _request(
          'tools/list', {'cursor': ?cursor},
          timeout: timeouts.list, cancelled: cancelled);
      for (final t in result['tools'] as List? ?? const []) {
        if (t case {'name': final String name}) {
          final description = t['description'], schema = t['inputSchema'];
          tools.add(McpTool(
            name: name,
            description: description is String ? description : '',
            schema: schema is Map ? schema.cast<String, Object?>() : const {},
          ));
        }
      }
      cursor = result['nextCursor'];
      if (cursor == null) break;
    }
    return tools;
  }

  /// The `result` of `tools/call`.
  Future<Map<String, Object?>> callTool(
          String name, Map<String, Object?> arguments,
          {Future<void>? cancelled}) =>
      _request('tools/call', {'name': name, 'arguments': arguments},
          timeout: timeouts.call, cancelled: cancelled);

  void close() {
    _closed = true;
    _pipe?.close();
  }
}

class _Request {
  _Request(this.id, this.result);
  final int id;
  final Future<Map<String, Object?>> result;
}

/// JSON-RPC over the pipes of one process.
class _Pipe {
  _Pipe(this.process, this.connection) {
    final lines = StringBuffer();
    final decoder = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(_Sink((chunk) {
      var start = 0;
      for (var end = chunk.indexOf('\n');
          end >= 0;
          end = chunk.indexOf('\n', start)) {
        lines.write(chunk.substring(start, end));
        _receive(lines.toString());
        lines.clear();
        start = end + 1;
      }
      lines.write(chunk.substring(start));
      if (lines.length > _maxLine) {
        lines.clear();
        close();
      }
    }));
    process.stdout.listen(decoder.add,
        onError: (Object _) {}, onDone: _stdoutDone.complete);
    process.stderr.listen((data) {
      _stderr.addAll(data);
      if (_stderr.length > 8000) {
        _stderr.removeRange(0, _stderr.length - 4000);
      }
    }, onError: (Object _) {}, onDone: _stderrDone.complete);
    process.exitCode.then(_exited);
  }

  static const _maxLine = 16 * 1024 * 1024;

  final SandboxProcess process;
  final McpConnection connection;
  final _pending = <int, Completer<Map<String, Object?>>>{};
  final _stderr = <int>[];
  final _stdoutDone = Completer<void>();
  final _stderrDone = Completer<void>();
  var _nextId = 1;
  var dead = false;
  var _closing = false;

  /// The end of what the server logged, for error messages.
  String get tail {
    final text = plainText(_stderr).trim();
    if (text.isEmpty) return '';
    return '\nstderr:\n'
        '${text.length > 2000 ? text.substring(text.length - 2000) : text}';
  }

  Future<void> _exited(int code) async {
    dead = true;
    // The last answer and the reason for the exit may still be in the pipes.
    await Future.wait([_stdoutDone.future, _stderrDone.future])
        .timeout(const Duration(milliseconds: 500), onTimeout: () => const []);
    _failAll(McpException(_closing
        ? 'The connection was closed.'
        : 'The server process exited with code $code.$tail'));
    if (!_closing) {
      // Children it left behind go with it.
      process.kill();
      connection.onExit?.call();
    }
  }

  void _failAll(McpException error) {
    for (final c in _pending.values.toList()) {
      c.completeError(error);
    }
    _pending.clear();
  }

  void send(Map<String, Object?> message) {
    if (dead || _closing) return;
    process.write(utf8.encode('${jsonEncode(message)}\n'));
  }

  _Request request(String method, Map<String, Object?> params,
      {required Duration timeout,
      Future<void>? cancelled,
      bool cancellable = true}) {
    final id = _nextId++;
    final completer = Completer<Map<String, Object?>>();
    // Nobody may be waiting any more when it fails.
    completer.future.ignore();
    if (dead || _closing) {
      completer.completeError(
          McpException('The server is not running.$tail'));
      return _Request(id, completer.future);
    }
    _pending[id] = completer;
    void abandon(String why) {
      if (_pending.remove(id) == null) return;
      if (cancellable) {
        send({
          'jsonrpc': '2.0',
          'method': 'notifications/cancelled',
          'params': {'requestId': id, 'reason': why},
        });
      }
      completer.completeError(McpException(why));
    }

    final timer = Timer(timeout,
        () => abandon('No answer to $method in ${timeout.inSeconds} s.$tail'));
    unawaited(completer.future.then((_) {}, onError: (_) {})
        .whenComplete(timer.cancel));
    unawaited(cancelled?.then((_) => abandon('Stopped by the user.')));
    send({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params});
    return _Request(id, completer.future);
  }

  /// Drops a request whose answer is not wanted any more.
  void forget(int id) {
    final c = _pending.remove(id);
    c?.completeError(const McpException('Dropped.'));
  }

  void _receive(String line) {
    final Object? message;
    try {
      message = jsonDecode(line);
    } on FormatException {
      return; // A stray print on stdout.
    }
    if (message is! Map) return;
    final id = message['id'];
    if (message['method'] case final String method) {
      // A request from the server (old protocol only); notifications are
      // ignored.
      if (id == null || connection.isModern) return;
      send({
        'jsonrpc': '2.0',
        'id': id,
        if (method == 'ping')
          'result': <String, Object?>{}
        else
          'error': {'code': -32601, 'message': 'Method not found'},
      });
      return;
    }
    final completer = _pending.remove(id);
    if (completer == null) return;
    if (message['error'] case final Map error) {
      completer.completeError(
          _RpcError(error['code'], error['data'], '${error['message']}'));
    } else if (message['result'] case final Map result) {
      completer.complete(result.cast<String, Object?>());
    } else {
      completer.completeError(const McpException('Malformed response.'));
    }
  }

  /// Closes stdin, then kills whatever has not left.
  void close() {
    if (_closing) return;
    _closing = true;
    _failAll(const McpException('The connection was closed.'));
    process.closeStdin();
    unawaited(process.exitCode
        .timeout(const Duration(seconds: 1), onTimeout: () => -1)
        // Also after a normal exit: children may be left.
        .whenComplete(process.kill));
  }
}

class _Sink implements Sink<String> {
  _Sink(this.onData);
  final void Function(String) onData;
  @override
  void add(String data) => onData(data);
  @override
  void close() {}
}
