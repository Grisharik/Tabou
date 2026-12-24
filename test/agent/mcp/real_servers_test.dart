// Runs the client against published servers installed with npm:
// flutter test test/agent/mcp/real_servers_test.dart \
//   --dart-define=REAL_MCP=/path/with/legacy/and/modern/node_modules
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/agent/mcp/mcp_connection.dart';
import 'package:tabou/core/tools.dart';

import '../../support/fake_sandbox.dart';

void main() {
  const root = String.fromEnvironment('REAL_MCP');

  for (final era in ['legacy', 'modern']) {
    test('server-everything, $era', () async {
      final sandbox = FakeSandbox();
      final script = '$root/$era/node_modules/@modelcontextprotocol/'
          'server-everything/dist/index.js';
      expect(File(script).existsSync(), isTrue, reason: script);
      final connection = McpConnection(sandbox,
          McpServerConfig(name: 'e', command: 'exec node $script stdio'));
      addTearDown(connection.close);

      await connection.connect();
      expect(connection.isModern, era == 'modern');
      final tools = await connection.listTools();
      final names = tools.map((t) => t.name).toSet();
      expect(names, containsAll(['echo', 'get-sum', 'get-tiny-image']));
      // ignore: avoid_print
      print('$era: ${connection.isModern ? 'modern' : 'initialize'}, '
          '${tools.length} tools: ${names.join(', ')}');

      Future<Object?> call(String name, Map<String, Object?> args) async {
        final r = await connection.callTool(name, args);
        return (r['content'] as List).map((c) => (c as Map)['type'] == 'text'
            ? c['text']
            : c['type'] == 'image'
                ? '<${c['mimeType']}>'
                : '<${c['type']}>').join(' | ');
      }

      expect(await call('echo', {'message': 'привет'}), contains('привет'));
      expect(await call('get-sum', {'a': 2, 'b': 3}), contains('5'));
      expect(await call('get-tiny-image', {}), contains('<image/png>'));
      final bad = await connection.callTool('get-sum', {'a': 'x'});
      expect(bad['isError'], isTrue);

      connection.close();
      await sandbox.processes.single.exitCode
          .timeout(const Duration(seconds: 5));
    }, skip: root.isEmpty);
  }
}
