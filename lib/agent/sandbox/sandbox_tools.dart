import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../core/models.dart';
import '../../core/tools.dart';
import '../../l10n/l10n.dart';
import '../agent_tool.dart';
import '../mcp/process_util.dart';
import 'chat_files.dart';
import 'image_info.dart';
import 'sandbox.dart';

/// Where the work of a chat starts, so that chats do not mix up their files.
/// Nothing keeps the model inside.
String chatFolder(String conversationId) {
  final id = conversationId.startsWith('bot-')
      ? conversationId.substring(4)
      : conversationId;
  return '/root/chats/${id.length > 8 ? id.substring(0, 8) : id}';
}

/// Commands and files in the environment, starting in [folder].
List<AgentTool> sandboxTools(Sandbox sandbox, String folder) => [
      _Shell(sandbox, folder),
      _ReadFile(sandbox, folder),
      _WriteFile(sandbox, folder),
      _EditFile(sandbox, folder),
      _SendFile(sandbox, folder),
    ];

abstract class _SandboxTool implements AgentTool {
  _SandboxTool(this.sandbox, this.folder);
  final Sandbox sandbox;
  final String folder;

  /// [command] in the folder of the chat or in [cwd], relative to it. The
  /// folder is made on the way: the model may also have deleted it.
  String _there(String command, [String? cwd]) =>
      'mkdir -p -- ${quote(folder)} && cd -- ${quote(folder)}'
      '${cwd == null ? '' : ' && cd -- ${quote(cwd)}'} || exit 1\n$command';

  Future<ProcessResult> _collect(
    String command, {
    required Duration timeout,
    required Future<void> cancelled,
    String? cwd,
    List<int>? stdin,
    int maxBytes = 1 << 20,
  }) =>
      collect(sandbox, _there(command, cwd),
          timeout: timeout,
          cancelled: cancelled,
          stdin: stdin,
          maxBytes: maxBytes);

  /// Replaces the file in one step. The content goes over stdin, and a short
  /// write (a stopped run) leaves the old file in place.
  Future<void> _write(
      String path, List<int> data, ToolContext context) async {
    final result = await _collect(
        'set -e\n'
        'p=${quote(path)}\n'
        '[ -d "\$p" ] && exit 3\n'
        'if [ -L "\$p" ]; then p=\$(readlink -f -- "\$p"); fi\n'
        'd=\$(dirname -- "\$p")\n'
        'mkdir -p -- "\$d"\n'
        't=\$(mktemp "\$d/.write-XXXXXX")\n'
        'trap \'rm -f -- "\$t"\' EXIT\n'
        'cat > "\$t"\n'
        '[ "\$(stat -c %s -- "\$t")" = ${data.length} ] || '
        '{ echo "incomplete write" >&2; exit 5; }\n'
        'if [ -e "\$p" ]; then\n'
        '  chmod --reference="\$p" -- "\$t"\n'
        '  chown --reference="\$p" -- "\$t" 2>/dev/null || true\n'
        'else\n'
        '  chmod "\$(printf %o \$((0666 & ~0\$(umask))))" -- "\$t"\n'
        'fi\n'
        'mv -f -- "\$t" "\$p"',
        stdin: data,
        cancelled: context.cancelled,
        timeout: _fileTimeout);
    if (result.exitCode != 0) throw _BadCall(_fileError(result, path));
  }

  @override
  ToolGroup get group => ToolGroup.sandbox;

  @override
  Future<ToolOutput> run(Map<String, Object?> args, ToolContext context) async {
    try {
      return await execute(args, context);
    } on SandboxException catch (e) {
      return ToolOutput.error('The environment is not available: ${e.message} '
          'The user can set it up in the app settings.');
    } on _BadCall catch (e) {
      return ToolOutput.error(e.message);
    }
  }

  Future<ToolOutput> execute(Map<String, Object?> args, ToolContext context);
}

/// Wrong arguments or a file that cannot be handled.
class _BadCall implements Exception {
  _BadCall(this.message);
  final String message;
}

String _string(Map<String, Object?> args, String name, {bool empty = false}) {
  final v = args[name];
  if (v is! String || (!empty && v.isEmpty)) {
    throw _BadCall('"$name" must be a ${empty ? '' : 'non-empty '}string.');
  }
  return v;
}

/// A path that no command can take for an option.
String _path(Map<String, Object?> args) {
  final path = _string(args, 'path');
  return path.startsWith('-') ? './$path' : path;
}

int? _int(Map<String, Object?> args, String name) => switch (args[name]) {
      null => null,
      final num n => n.toInt(),
      final Object s => int.tryParse('$s') ??
          (throw _BadCall('"$name" must be a number.')),
    };

bool _bool(Map<String, Object?> args, String name) =>
    args[name] == true || args[name] == 'true';

/// The first line of a value for a one-line title.
String _short(Object? value) {
  final line = '${value ?? ''}'.trim().split('\n').first.runes.toList();
  return line.length > 60
      ? '${String.fromCharCodes(line.take(60))}…'
      : String.fromCharCodes(line);
}

Map<String, Object?> _object(
        Map<String, Object?> properties, List<String> required) =>
    {'type': 'object', 'properties': properties, 'required': required};

Map<String, Object?> _prop(String type, String description) =>
    {'type': type, 'description': description};

// ------------------------------------------------------------------- shell

class _Shell extends _SandboxTool {
  _Shell(super.sandbox, super.folder);

  static const _defaultTimeout = 120;
  static const _maxTimeout = 1800;

  @override
  RuleKey get rule => RuleKey.command;

  @override
  ToolSpec get spec => ToolSpec(
        name: 'shell',
        description: 'Run a bash command as root in your Ubuntu environment. '
            'Returns the combined stdout and stderr and the exit code. There '
            'is no terminal and no input: pass -y and the like. Use '
            'background=true for servers and other long-running processes.',
        schema: _object({
          'command': _prop('string', 'The command line, run by bash.'),
          'cwd': _prop('string', 'Working directory, default your folder.'),
          'timeout_seconds': _prop('integer',
              'Default $_defaultTimeout, at most $_maxTimeout.'),
          'background': _prop(
              'boolean',
              'Start detached and return at once with the pid and the log '
                  'file.'),
        }, [
          'command'
        ]),
      );

  @override
  String title(Map<String, Object?> args) =>
      tr('{0}: {1}',
          [_bool(args, 'background') ? tr('Background command') : tr('Command'), _short(args['command'])]);

  @override
  String detail(Map<String, Object?> args) => [
        '${args['command'] ?? ''}',
        if (args['cwd'] != null) tr('Folder: {0}', [args['cwd']]),
      ].join('\n');

  @override
  Future<ToolOutput> execute(
      Map<String, Object?> args, ToolContext context) async {
    final command = _string(args, 'command');
    final cwd = args['cwd'] == null ? null : _string(args, 'cwd');
    if (_bool(args, 'background')) {
      return _startBackground(command, cwd, context);
    }
    final seconds = (_int(args, 'timeout_seconds') ?? _defaultTimeout)
        .clamp(1, _maxTimeout);
    final output = TerminalText();
    final progress = _Throttle(() => context.onProgress(output.tail(4000)));
    final stdout = output.sink(), stderr = output.sink();
    final end = await runProcess(
      sandbox,
      _there(command, cwd),
      timeout: Duration(seconds: seconds),
      cancelled: context.cancelled,
      onStdout: (data) {
        stdout.add(data);
        progress.poke();
      },
      onStderr: (data) {
        stderr.add(data);
        progress.poke();
      },
    );
    progress.cancel();
    stdout.close();
    stderr.close();
    final text = output.text();
    final (note, failed) = switch (end.stop) {
      ProcessStop.timeout => (
          '[timed out after $seconds s, the process was killed]',
          true
        ),
      ProcessStop.cancelled => ('[stopped by the user]', true),
      null => ('[exit code: ${end.exitCode}]', end.exitCode != 0),
    };
    return ToolOutput(
        [if (text.isNotEmpty) text, note].join(text.endsWith('\n') ? '' : '\n'),
        isError: failed);
  }

  Future<ToolOutput> _startBackground(
      String command, String? cwd, ToolContext context) async {
    // A session of its own, detached from our pipes, outlives this call.
    final script = 'log=\$(mktemp /tmp/bg-XXXXXX) || exit 1\n'
        'setsid nohup bash -c ${quote(command)} >"\$log" 2>&1 </dev/null &\n'
        'printf \'%s %s\\n\' "\$!" "\$log"';
    final result = await _collect(script,
        cwd: cwd,
        cancelled: context.cancelled,
        timeout: const Duration(seconds: 30));
    final parts = utf8
        .decode(result.stdout, allowMalformed: true)
        .trim()
        .split('\n')
        .last
        .split(' ');
    if (result.exitCode != 0 || parts.length != 2) {
      return ToolOutput.error(
          'Could not start the process.\n${result.stderr.trim()}');
    }
    return ToolOutput('Started in the background. pid ${parts[0]}, log '
        '${parts[1]}. Read the log to see its output; kill -- -${parts[0]} '
        'stops it.');
  }
}

/// Calls [emit] at once and then at most every 200 ms while poked.
class _Throttle {
  _Throttle(this.emit);
  final void Function() emit;
  Timer? _timer;
  bool _again = false;

  void poke() {
    if (_timer != null) {
      _again = true;
      return;
    }
    emit();
    _timer = Timer(const Duration(milliseconds: 200), () {
      _timer = null;
      if (_again) {
        _again = false;
        poke();
      }
    });
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}

// ------------------------------------------------------------------- files

const _fileTimeout = Duration(seconds: 120);

String _fileError(ProcessResult r, String path) => switch (r.exitCode) {
      3 => '$path is a directory.',
      4 => '$path does not exist or is not a regular file.',
      _ => 'Failed for $path: ${r.stderr.trim()}',
    };

/// Exits 3 for a directory and 4 for anything else that is not a file.
String _requireFile(String path) => 'p=${quote(path)}\n'
    '[ -d "\$p" ] && exit 3\n'
    '[ -f "\$p" ] || exit 4\n';

class _ReadFile extends _SandboxTool {
  _ReadFile(super.sandbox, super.folder);

  static const _defaultLimit = 2000;
  static const _maxChars = 28000;
  static const _maxLine = 2000;
  static const _maxImage = 4 * 1024 * 1024;

  @override
  RuleKey get rule => RuleKey.file;

  @override
  ToolSpec get spec => ToolSpec(
        name: 'read_file',
        description: 'Read a text file from your Ubuntu environment, with '
            'line numbers. A JPEG image up to 4 MB is shown to you.',
        schema: _object({
          'path': _prop('string', 'Relative paths start in your folder.'),
          'offset': _prop('integer', 'First line to read, from 1.'),
          'limit':
              _prop('integer', 'Number of lines, default $_defaultLimit.'),
        }, [
          'path'
        ]),
      );

  @override
  String title(Map<String, Object?> args) =>
      tr('Reading a file: {0}', [_short(args['path'])]);

  @override
  String detail(Map<String, Object?> args) => '${args['path'] ?? ''}';

  @override
  Future<ToolOutput> execute(
      Map<String, Object?> args, ToolContext context) async {
    final path = _path(args);
    final offset = _int(args, 'offset') ?? 1;
    final limit = _int(args, 'limit') ?? _defaultLimit;
    if (offset < 1 || limit < 1) {
      throw _BadCall('"offset" and "limit" start at 1.');
    }

    // The first bytes say what the file is; the rest is read only as needed.
    final head = await _collect(
        '${_requireFile(path)}'
        'stat -Lc %s -- "\$p" >&2\n'
        'head -c 8192 -- "\$p"',
        cancelled: context.cancelled,
        timeout: _fileTimeout);
    if (head.exitCode != 0) return ToolOutput.error(_fileError(head, path));
    final size = int.tryParse(head.stderr.trim().split('\n').last) ?? 0;
    final bytes = head.stdout;

    if (imageType(bytes) case final type?) {
      return _image(path, type, size, context);
    }
    if (bytes.contains(0)) {
      return ToolOutput.error('$path is a binary file of $size bytes. Inspect '
          'it with shell commands.');
    }

    // sed stops at the last wanted line; the extra one tells if more follow.
    // cut bounds lines that would not fit anyway.
    final last = offset + limit;
    final result = await _collect(
        '${_requireFile(path)}'
        'sed -n \'$offset,${last}p;${last}q\' -- "\$p" | cut -b -${_maxLine * 4}',
        cancelled: context.cancelled,
        timeout: _fileTimeout,
        maxBytes: 2 * 1024 * 1024);
    if (result.exitCode != 0 && !result.truncated) {
      return ToolOutput.error(_fileError(result, path));
    }
    final lines = utf8
        .decode(result.stdout, allowMalformed: true)
        .split('\n');
    if (lines.last.isEmpty) lines.removeLast();
    if (lines.isEmpty) {
      return ToolOutput(size == 0
          ? '$path is empty.'
          : '$path has fewer than $offset lines.');
    }

    final out = StringBuffer();
    var shown = 0;
    for (final raw in lines.take(limit)) {
      var line = raw.endsWith('\r') ? raw.substring(0, raw.length - 1) : raw;
      if (line.length > _maxLine) {
        line = '${line.substring(0, _maxLine)} [line cut]';
      }
      final row = '${(offset + shown).toString().padLeft(6)}\t$line\n';
      if (out.length + row.length > _maxChars && shown > 0) break;
      out.write(row);
      shown++;
    }
    if (shown < lines.length || result.truncated) {
      out.write('[more lines follow: continue with offset ${offset + shown}]');
    }
    return ToolOutput(out.toString());
  }

  Future<ToolOutput> _image(
      String path, String type, int size, ToolContext context) async {
    ToolOutput note(String why) =>
        ToolOutput('$path is a $type image of $size bytes. $why');
    if (type != 'JPEG') {
      return note('It cannot be shown to you; convert it to JPEG (for example '
          'with python3 Pillow) and read that.');
    }
    if (size > _maxImage) {
      return note('It is larger than 4 MB; scale it down to see it.');
    }
    final r = await _collect('${_requireFile(path)}cat -- "\$p"',
        cancelled: context.cancelled,
        timeout: _fileTimeout,
        maxBytes: _maxImage);
    if (r.exitCode != 0 || r.truncated) {
      return ToolOutput.error(_fileError(r, path));
    }
    final image = jpegImage(r.stdout);
    if (image == null) return note('It is damaged and cannot be shown.');
    return ToolOutput(
        '$path: JPEG ${image.width}x${image.height}, shown below.',
        images: [image]);
  }
}

class _WriteFile extends _SandboxTool {
  _WriteFile(super.sandbox, super.folder);

  @override
  RuleKey get rule => RuleKey.file;

  @override
  ToolSpec get spec => ToolSpec(
        name: 'write_file',
        description: 'Create or replace a file in your Ubuntu environment. '
            'Parent directories are created.',
        schema: _object({
          'path': _prop('string', 'Relative paths start in your folder.'),
          'content': _prop('string', 'The whole new content.'),
        }, [
          'path',
          'content'
        ]),
      );

  @override
  String title(Map<String, Object?> args) =>
      tr('Writing a file: {0}', [_short(args['path'])]);

  @override
  String detail(Map<String, Object?> args) =>
      '${args['path'] ?? ''}\n\n${args['content'] ?? ''}';

  @override
  Future<ToolOutput> execute(
      Map<String, Object?> args, ToolContext context) async {
    final path = _path(args);
    final data = utf8.encode(_string(args, 'content', empty: true));
    await _write(path, data, context);
    return ToolOutput('Wrote ${data.length} bytes to $path.');
  }
}

class _EditFile extends _SandboxTool {
  _EditFile(super.sandbox, super.folder);

  static const _maxSize = 5 * 1024 * 1024;

  @override
  RuleKey get rule => RuleKey.file;

  @override
  ToolSpec get spec => ToolSpec(
        name: 'edit_file',
        description: 'Replace text in a file of your Ubuntu environment. '
            'old_text must match exactly and occur once, unless replace_all '
            'is set.',
        schema: _object({
          'path': _prop('string', 'Relative paths start in your folder.'),
          'old_text': _prop('string', 'Text to replace.'),
          'new_text': _prop('string', 'Its replacement.'),
          'replace_all': _prop('boolean', 'Replace every occurrence.'),
        }, [
          'path',
          'old_text',
          'new_text'
        ]),
      );

  @override
  String title(Map<String, Object?> args) =>
      tr('Editing a file: {0}', [_short(args['path'])]);

  @override
  String detail(Map<String, Object?> args) => tr('{0}\n\nBefore:\n{1}\n\n'
      'After:\n{2}{3}',
      [args['path'] ?? '', args['old_text'] ?? '', args['new_text'] ?? '', _bool(args, 'replace_all') ? tr('\n\nAll matches') : '']);

  @override
  Future<ToolOutput> execute(
      Map<String, Object?> args, ToolContext context) async {
    final path = _path(args);
    var from = _string(args, 'old_text');
    var to = _string(args, 'new_text', empty: true);
    final r = await _collect('${_requireFile(path)}cat -- "\$p"',
        cancelled: context.cancelled,
        timeout: _fileTimeout,
        maxBytes: _maxSize);
    if (r.truncated) {
      return ToolOutput.error('$path is larger than 5 MB. Edit it with shell '
          'commands.');
    }
    if (r.exitCode != 0) return ToolOutput.error(_fileError(r, path));
    final String text;
    try {
      // A lossy decode would damage the rest of the file when written back.
      text = const Utf8Codec().decode(r.stdout);
    } on FormatException {
      return ToolOutput.error('$path is not UTF-8 text.');
    }
    // utf8 decoding drops a byte order mark; put it back.
    final bom = r.stdout.length >= 3 &&
        r.stdout[0] == 0xEF &&
        r.stdout[1] == 0xBB &&
        r.stdout[2] == 0xBF;
    if (!text.contains(from) && text.contains('\r\n')) {
      String crlf(String s) =>
          s.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n');
      from = crlf(from);
      to = crlf(to);
    }
    if (from == to) throw _BadCall('old_text and new_text are the same.');
    final count = from.allMatches(text).length;
    if (count == 0) return ToolOutput.error('old_text was not found in $path.');
    final all = _bool(args, 'replace_all');
    if (count > 1 && !all) {
      return ToolOutput.error('old_text occurs $count times in $path. Add '
          'context to make it unique, or set replace_all.');
    }
    final changed =
        all ? text.replaceAll(from, to) : text.replaceFirst(from, to);
    await _write(
        path,
        [
          if (bom) ...const [0xEF, 0xBB, 0xBF],
          ...utf8.encode(changed),
        ],
        context);
    return ToolOutput('Replaced $count ${count == 1 ? 'place' : 'places'} in '
        '$path.');
  }
}

class _SendFile extends _SandboxTool {
  _SendFile(super.sandbox, super.folder);

  /// Null: the file only goes to the user, who could read it anyway.
  @override
  RuleKey? get rule => null;

  static const _maxFiles = 10;

  @override
  ToolSpec get spec => ToolSpec(
        name: 'send_file',
        description: 'Send files from your Ubuntu environment to the user. '
            'They appear in the chat: PNG, JPEG, GIF and WebP pictures are '
            'shown, any other file gets a download button. Send files that '
            'belong together in one call with "files": several pictures then '
            'become one gallery. Up to $_maxFiles files of 2 GB each; pack a '
            'folder into an archive first. This is the only way '
            ' the user can get your files, so send every result they '
            'asked for.',
        schema: _object({
          'path': _prop('string',
              'The file, when it is only one. Relative paths start in your '
                  'folder.'),
          'name': _prop('string',
              'File name for the user, default the name in the path.'),
          'caption': _prop('string',
              'A few words about the file, in the language of the user.'),
          'files': {
            'type': 'array',
            'description': 'Several files instead of "path".',
            'items': _object({
              'path': _prop('string', 'As above.'),
              'name': _prop('string', 'As above.'),
              'caption': _prop('string', 'As above.'),
            }, [
              'path'
            ]),
          },
        }, const []),
      );

  /// The files of a call. Models also send the list as text, or paths alone.
  static List<Map<String, Object?>> _items(Map<String, Object?> args) {
    var files = args['files'];
    if (files is String && files.trim().startsWith('[')) {
      try {
        files = jsonDecode(files);
      } on FormatException {
        // Reported below as a wrong list.
      }
    }
    if (files == null || files is List && files.isEmpty) return [args];
    if (files is! List) throw _BadCall('"files" must be a list.');
    return [
      if (args['path'] case final String path when path.isNotEmpty)
        if (!files.any((f) => f == path || f is Map && f['path'] == path)) args,
      for (final f in files)
        switch (f) {
          final String path => {'path': path},
          final Map<Object?, Object?> m => m.cast<String, Object?>(),
          _ => throw _BadCall('Each of "files" must have a "path".'),
        },
    ];
  }

  @override
  String title(Map<String, Object?> args) {
    final paths = _paths(args);
    return paths.length == 1
        ? tr('Sending a file: {0}', [_short(paths.single)])
        : tr('Sending files: {0}', [paths.length]);
  }

  @override
  String detail(Map<String, Object?> args) => _paths(args).join('\n');

  static List<Object?> _paths(Map<String, Object?> args) {
    try {
      return [for (final f in _items(args)) f['path']];
    } on _BadCall {
      return [args['path']];
    }
  }

  @override
  Future<ToolOutput> execute(
      Map<String, Object?> args, ToolContext context) async {
    final items = _items(args);
    if (items.length > _maxFiles) {
      return ToolOutput.error('At most $_maxFiles files in one call.');
    }
    final files = <(ChatFile, StoredFile)>[];
    final report = <String>[];
    for (final item in items) {
      try {
        final (file, stored) = await _read(item, context);
        files.add((file, stored));
        report.add('Sent ${file.name} (${file.size} bytes) to the user'
            '${file.isImage ? ', shown as a picture' : ''}.');
      } on _BadCall catch (e) {
        report.add(items.length == 1 ? e.message : 'Not sent: ${e.message}');
      }
    }
    final text = report.join('\n');
    return files.isEmpty
        ? ToolOutput.error(text)
        : ToolOutput(text, files: files);
  }

  Future<(ChatFile, StoredFile)> _read(
      Map<String, Object?> args, ToolContext context) async {
    final path = _path(args);
    final given = args['name'] == null ? '' : _string(args, 'name', empty: true);
    final name = safeFileName(given.isEmpty ? path : given);
    final r = await _collect(
        '${_requireFile(path)}'
        'stat -Lc "%s %Y" -- "\$p"',
        cancelled: context.cancelled,
        timeout: _fileTimeout);
    if (r.exitCode != 0) throw _BadCall(_fileError(r, path));
    final stamp = utf8.decode(r.stdout).trim();
    final size = int.parse(stamp.split(' ').first);
    if (size == 0) throw _BadCall('$path is empty.');
    if (size > maxFileSize) {
      throw _BadCall('$path is larger than 2 GB. Compress or split it.');
    }
    final stored =
        await context.storeFile!(_content(path, size, stamp, context));
    final picture = pictureSize(stored);
    final caption = '${args['caption'] ?? ''}'
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return (
      ChatFile(
          name: name,
          size: stored.size,
          width: picture?.$1,
          height: picture?.$2,
          caption: caption.length > 300
              ? '${String.fromCharCodes(caption.runes.take(300))}…'
              : caption),
      stored
    );
  }

  Stream<Uint8List> _content(
      String path, int size, String stamp, ToolContext context) async* {
    for (var at = 0; at < size; at += filePiece) {
      final length = size - at < filePiece ? size - at : filePiece;
      final r = await _collect(
          '${_requireFile(path)}'
          '[ "\$(stat -Lc "%s %Y" -- "\$p")" = ${quote(stamp)} ] || exit 5\n'
          'tail -c +${at + 1} -- "\$p" | head -c $length',
          cancelled: context.cancelled,
          timeout: _fileTimeout,
          maxBytes: length);
      if (r.exitCode != 0 && r.exitCode != 5) {
        throw _BadCall(_fileError(r, path));
      }
      if (r.exitCode == 5 || r.stdout.length != length) {
        throw _BadCall('$path changed while it was being sent. Send it again '
            'when it is complete.');
      }
      yield r.stdout;
    }
  }
}

/// The last part of [path] without characters that file systems refuse or that
/// disguise the real name.
///
/// [hidden] keeps a leading dot, as in `.env`.
String safeFileName(String path, {bool hidden = false}) {
  final parts = path.split('/').where((s) => s.isNotEmpty);
  var name = (parts.isEmpty ? '' : parts.last)
      .replaceAll(
          RegExp(r'[\x00-\x1F\x7F\\:*?"<>|\u200B-\u200F\u202A-\u202E'
              r'\u2066-\u2069]'),
          '_')
      .trim();
  final dotted = hidden && RegExp(r'^\.[^.]').hasMatch(name);
  name = name.replaceFirst(RegExp(r'^\.+'), '');
  if (dotted && name.isNotEmpty) name = '.$name';
  if (name.isEmpty) return 'file';
  if (name.length <= 100) return name;
  // The extension says what opens the file.
  final dot = name.lastIndexOf('.');
  final end = dot > 0 && name.length - dot <= 12 ? name.substring(dot) : '';
  return '${name.substring(0, 100 - end.length)}$end';
}

/// Reads the size of a JPEG and drops its metadata segments (EXIF and the
/// like). Null when it is not a readable JPEG.
ChatImage? jpegImage(Uint8List b) {
  if (b.length < 4 || b[0] != 0xFF || b[1] != 0xD8) return null;
  final out = BytesBuilder()..add(const [0xFF, 0xD8]);
  var i = 2;
  int? width, height;
  while (i + 4 <= b.length && b[i] == 0xFF) {
    final marker = b[i + 1];
    if (marker == 0xFF) {
      i++;
      continue;
    }
    if (marker == 0xDA) {
      // Image data: the rest is copied as it is.
      if (width == null || height == null) return null;
      out.add(Uint8List.sublistView(b, i));
      return ChatImage(
          bytes: out.takeBytes(), width: width, height: height);
    }
    final length = (b[i + 2] << 8) | b[i + 3];
    final end = i + 2 + length;
    if (length < 2 || end > b.length) return null;
    final isFrame = marker >= 0xC0 &&
        marker <= 0xCF &&
        marker != 0xC4 &&
        marker != 0xC8 &&
        marker != 0xCC;
    if (isFrame && length >= 7) {
      height = (b[i + 5] << 8) | b[i + 6];
      width = (b[i + 7] << 8) | b[i + 8];
    }
    // APP1..APP13 and comments; APP0 (JFIF) and APP14 (colour transform) stay.
    final metadata = (marker >= 0xE1 && marker <= 0xED) ||
        marker == 0xEF ||
        marker == 0xFE;
    if (!metadata) out.add(Uint8List.sublistView(b, i, end));
    i = end;
  }
  return null;
}
