import 'dart:convert';
import 'dart:typed_data';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../mcp/process_util.dart';
import 'image_info.dart';
import 'sandbox.dart';
import 'sandbox_tools.dart';

const _timeout = Duration(minutes: 3);

const maxFileSize = 2 * 1024 * 1024 * 1024;

const filePiece = 16 << 20;

const _maxPictureSize = 50 * 1024 * 1024;

/// Decoding more could take all the memory of the phone.
const _maxPixels = 50 * 1000 * 1000;

(int, int)? pictureSize(StoredFile file) {
  if (file.size > _maxPictureSize) return null;
  final size = imageSize(file.head);
  return size == null || size.$1 * size.$2 > _maxPixels ? null : size;
}

/// Throws [SandboxException] when no file could be put into the environment.
Future<void> checkSandbox(Sandbox sandbox) async {
  final r = await collect(sandbox, 'true', timeout: const Duration(seconds: 30));
  if (r.exitCode != 0) {
    throw SandboxException(tr('The Ubuntu environment is not '
        'installed or does not respond.'));
  }
}

/// Puts a file of the user into [folder]: a file that is already there is
/// never replaced.
class SandboxUpload {
  SandboxUpload(this._sandbox, this._folder, String name, String id,
      {Future<void>? cancelled})
      : name = safeFileName(name, hidden: true),
        _temporary = './.upload-$id',
        _cancelled = cancelled;
  final Sandbox _sandbox;
  final String _folder, _temporary;
  final String name;
  final Future<void>? _cancelled;

  final _waiting = BytesBuilder();
  var _written = 0;
  bool _started = false;

  Future<void> add(Uint8List data) async {
    _waiting.add(data);
    if (_waiting.length >= filePiece) await _flush();
  }

  /// Returns the name the file got.
  Future<String> finish() {
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final end = dot > 0 ? name.substring(dot) : '';
    return _flush('chmod 644 -- "\$t"\n'
        'n=${quote(name)}\n'
        'i=2\n'
        'while [ -e "./\$n" ] || [ -L "./\$n" ]; do\n'
        '  n=${quote(stem)}-\$i${quote(end)}\n'
        '  i=\$((i + 1))\n'
        'done\n'
        'mv -- "\$t" "./\$n"\n'
        'printf %s "\$n"');
  }

  Future<String> _flush([String then = '']) async {
    final data = _waiting.takeBytes();
    final before = _written;
    _written += data.length;
    _started = true;
    final r = await collect(
        _sandbox,
        'set -e\n'
        'mkdir -p -- ${quote(_folder)}\n'
        'cd -- ${quote(_folder)}\n'
        't=${quote(_temporary)}\n'
        '${before == 0 ? '(umask 077; : > "\$t")\n' : ''}'
        '[ "\$(stat -c %s -- "\$t")" = $before ]\n'
        'cat >> "\$t"\n'
        '[ "\$(stat -c %s -- "\$t")" = $_written ]\n'
        '$then',
        stdin: data,
        cancelled: _cancelled,
        timeout: _timeout);
    if (r.exitCode != 0) {
      throw SandboxException(r.stderr.contains('No space left')
          ? tr('Not enough space on the phone.')
          : tr('Could not pass the file “{0}” to Ubuntu.', [name]));
    }
    return utf8.decode(r.stdout);
  }

  Future<void> abort() async {
    if (!_started) return;
    try {
      await collect(_sandbox,
          'cd -- ${quote(_folder)} && rm -f -- ${quote(_temporary)}',
          timeout: _timeout);
    } on SandboxException {
      return;
    }
  }
}
