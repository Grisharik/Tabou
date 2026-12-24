import 'dart:convert';
import 'dart:typed_data';

import '../../l10n/l10n.dart';
import '../mcp/process_util.dart';
import 'sandbox.dart';
import 'sandbox_tools.dart';

const _timeout = Duration(minutes: 3);

/// Throws [SandboxException] when no file could be put into the environment.
Future<void> checkSandbox(Sandbox sandbox) async {
  final r = await collect(sandbox, 'true', timeout: const Duration(seconds: 30));
  if (r.exitCode != 0) {
    throw SandboxException(tr('The Ubuntu environment is not '
        'installed or does not respond.'));
  }
}

/// Puts a file of the user into [folder] and returns the name it got there: a
/// file that is already there is never replaced.
Future<String> putFile(
    Sandbox sandbox, String folder, String name, Uint8List data) async {
  name = safeFileName(name, hidden: true);
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final end = dot > 0 ? name.substring(dot) : '';
  final r = await collect(
      sandbox,
      'set -e\n'
      'mkdir -p -- ${quote(folder)}\n'
      'cd -- ${quote(folder)}\n'
      't=\$(mktemp ./.upload-XXXXXX)\n'
      'trap \'rm -f -- "\$t"\' EXIT\n'
      'cat > "\$t"\n'
      '[ "\$(stat -c %s -- "\$t")" = ${data.length} ]\n'
      'chmod 644 -- "\$t"\n'
      'n=${quote(name)}\n'
      'i=2\n'
      'while [ -e "./\$n" ] || [ -L "./\$n" ]; do\n'
      '  n=${quote(stem)}-\$i${quote(end)}\n'
      '  i=\$((i + 1))\n'
      'done\n'
      'mv -- "\$t" "./\$n"\n'
      'printf %s "\$n"',
      stdin: data,
      timeout: _timeout);
  if (r.exitCode != 0) {
    throw SandboxException(r.stderr.contains('No space left')
        ? tr('Not enough space on the phone.')
        : tr('Could not pass the file “{0}” to Ubuntu.', [name]));
  }
  return utf8.decode(r.stdout);
}

