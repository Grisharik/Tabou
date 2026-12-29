import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/agent/agent_tool.dart';
import 'package:tabou/agent/mcp/process_util.dart';
import 'package:tabou/agent/sandbox/chat_files.dart';
import 'package:tabou/agent/sandbox/sandbox.dart';
import 'package:tabou/agent/sandbox/sandbox_tools.dart';
import 'package:tabou/agent/sandbox/unsupported_sandbox.dart';
import 'package:tabou/core/tools.dart';

import '../support/fake_sandbox.dart';
import '../support/fakes.dart';

/// The segments of a 3x2 JPEG with an EXIF block.
List<int> _jpegWithExif() {
  List<int> segment(int marker, List<int> data) =>
      [0xFF, marker, 0, data.length + 2, ...data];
  return [
    0xFF, 0xD8, //
    ...segment(0xE1, 'Exif\x00\x00SECRET'.codeUnits),
    ...segment(0xC0, [8, 0, 2, 0, 3, 1, 1, 0x11, 0]),
    ...segment(0xDA, [1, 1, 0, 0, 63, 0]),
    0x12, 0x34, 0xFF, 0xD9,
  ];
}

void main() {
  late FakeSandbox sandbox;
  late Directory dir;
  late Map<String, AgentTool> tools;
  late FakeRepository repo;

  setUp(() {
    sandbox = FakeSandbox();
    repo = FakeRepository();
    dir = Directory.systemTemp.createTempSync('tools');
    tools = {for (final t in sandboxTools(sandbox, '${dir.path}/chat')) t.spec.name: t};
  });
  tearDown(() async {
    await sandbox.disconnect();
    dir.deleteSync(recursive: true);
  });

  Future<ToolOutput> run(String name, Map<String, Object?> args,
          {Future<void>? cancelled, void Function(String)? onProgress}) =>
      tools[name]!.run(
          args,
          ToolContext(
              cancelled: cancelled ?? Completer<void>().future,
              onProgress: onProgress ?? (_) {},
              storeFile: repo.storeFile));

  Future<ToolOutput> shell(String command,
          {Map<String, Object?> more = const {}}) =>
      run('shell', {'command': command, 'cwd': dir.path, ...more});

  test('rules, groups and titles', () {
    expect(tools.keys, ['shell', 'read_file', 'write_file', 'edit_file', 'send_file']);
    expect(tools['send_file']!.rule, isNull);
    expect(tools['shell']!.rule, RuleKey.command);
    for (final n in ['read_file', 'write_file', 'edit_file']) {
      expect(tools[n]!.rule, RuleKey.file);
    }
    expect(tools.values.every((t) => t.group == ToolGroup.sandbox), isTrue);
    expect(tools['shell']!.title({'command': 'apt install -y jq\necho'}),
        'Команда: apt install -y jq');
    expect(tools['shell']!.detail({'command': 'a\nb'}), 'a\nb');
    expect(tools['write_file']!.detail({'path': '/a', 'content': 'text'}),
        '/a\n\ntext');
    // Bad arguments never throw.
    for (final t in tools.values) {
      t.title({'command': 1, 'path': null});
      t.detail({});
    }
  });

  test('work starts in the folder of the chat and may leave it', () async {
    final chat = '${dir.resolveSymbolicLinksSync()}/chat';
    await run('write_file', {'path': 'a.txt', 'content': 'x'});
    expect(File('$chat/a.txt').readAsStringSync(), 'x');
    expect((await run('shell', {'command': 'pwd; ls'})).text,
        startsWith('$chat\na.txt'));
    await run('shell', {'command': 'mkdir sub'});
    expect((await run('shell', {'command': 'pwd', 'cwd': 'sub'})).text,
        startsWith('$chat/sub'));
    expect((await run('shell', {'command': 'pwd', 'cwd': '/usr'})).text,
        startsWith('/usr'));
    final missing = await run('shell', {'command': 'pwd', 'cwd': 'none'});
    expect(missing.isError, isTrue);
    expect(missing.text, contains('none'));
    // The model may have deleted it.
    Directory(chat).deleteSync(recursive: true);
    expect((await run('shell', {'command': 'pwd'})).text, startsWith(chat));

    expect(chatFolder('bot-12345678-aaaa'), '/root/chats/12345678');
    expect(chatFolder('87654321-aaaa'), '/root/chats/87654321');
  });

  test('send_file hands over pictures and files', () async {
    String at(String n) => '${dir.path}/$n';
    // A PNG header is enough to know the size.
    final png = [
      ...[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
      ...[0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 1, 0, 0, 0, 0, 80, 8, 6, 0, 0, 0],
    ];
    File(at('a b.png')).writeAsBytesSync(png);
    var r = await run('send_file', {'path': at('a b.png')});
    expect(r.isError, isFalse, reason: r.text);
    var (file, stored) = r.files.single;
    expect((file.name, file.width, file.height), ('a b.png', 256, 80));
    expect(repo.stored[stored.id], png);

    File(at('x')).writeAsBytesSync([0, 1, 2]);
    r = await run('send_file', {'path': at('x'), 'name': '../.отчёт\u202E.pdf'});
    (file, stored) = r.files.single;
    expect((file.name, file.size, file.isImage), ('отчёт_.pdf', 3, false));

    File(at('empty')).createSync();
    for (final n in ['empty', 'missing', '']) {
      r = await run('send_file', {'path': at(n)});
      expect((r.isError, r.files.length), (true, 0), reason: n);
    }
    File(at('big')).openSync(mode: FileMode.write)
      ..truncateSync(maxFileSize + 1)
      ..closeSync();
    r = await run('send_file', {'path': at('big')});
    expect(r.text, contains('larger than 2 GB'));

    r = await run('send_file', {
      'files': [
        {'path': at('a b.png'), 'caption': ' Вид\nспереди '},
        at('x'),
        {'path': at('missing')},
      ],
    });
    expect(r.isError, isFalse);
    expect(r.text, contains('Not sent:'));
    expect([for (final (f, _) in r.files) (f.name, f.caption)],
        [('a b.png', 'Вид спереди'), ('x', '')]);
    final tool = tools['send_file']!;
    expect(tool.title({'files': ['a', 'b']}), 'Отправка файлов: 2');
    r = await run('send_file', {'files': 7});
    expect(r.isError, isTrue);
  });

  test('files larger than one piece arrive whole both ways', () async {
    final random = Random(1);
    final data = Uint8List.fromList(
        List.generate(2 * filePiece + 12345, (_) => random.nextInt(256)));
    final upload = SandboxUpload(sandbox, '${dir.path}/up', 'big.bin', 'x');
    for (var at = 0; at < data.length; at += 4 << 20) {
      await upload.add(Uint8List.sublistView(
          data, at, min(at + (4 << 20), data.length)));
    }
    expect(await upload.finish(), 'big.bin');
    final file = File('${dir.path}/up/big.bin');
    expect(listEquals(file.readAsBytesSync(), data), isTrue);
    expect(sandbox.commands, hasLength(3));

    final r = await run('send_file', {'path': file.path});
    final (sent, stored) = r.files.single;
    expect(sent.size, data.length);
    expect(listEquals(repo.stored[stored.id], data), isTrue);

    final broken = SandboxUpload(sandbox, '${dir.path}/up', 'no.bin', 'y');
    await broken.add(Uint8List(filePiece));
    await broken.abort();
    expect(Directory('${dir.path}/up').listSync(), hasLength(1));
  });

  group('shell', () {
    test('merges both streams and reports the exit code', () async {
      final ok = await shell('echo one; sleep 0.1; echo two >&2; sleep 0.1; '
          'echo three');
      expect(ok.text, 'one\ntwo\nthree\n[exit code: 0]');
      expect(ok.isError, isFalse);
      final bad = await shell('printf oops; exit 3');
      expect(bad.text, 'oops\n[exit code: 3]');
      expect(bad.isError, isTrue);
    });

    test('UTF-8 and escapes split between chunks', () async {
      // "привет" one byte at a time, then a colour sequence in two halves.
      final bytes = utf8.encode('привет');
      final parts = bytes
          .map((b) => "printf '\\x${b.toRadixString(16)}'; sleep 0.01")
          .join('; ');
      final r = await shell('$parts; printf \' \\x1b[3\'; sleep 0.05; '
          "printf '1mred\\x1b[0m \\x1b]0;title\\x07ok'; printf ' \\xff'");
      expect(r.text, 'привет red ok �\n[exit code: 0]');
    });

    test('carriage returns and CRLF', () async {
      final r = await shell(
          "printf '10%%\\r50%%\\r100%%\\ndone\\r\\nkept\\r'");
      expect(r.text, '100%\ndone\nkept\n[exit code: 0]');
    });

    test('very long output keeps both ends', () async {
      final r = await shell('seq 1 100000');
      expect(r.text, startsWith('1\n2\n'));
      expect(r.text, contains('characters left out'));
      expect(r.text, endsWith('99999\n100000\n[exit code: 0]'));
      expect(r.text.length, lessThan(60000));
    });

    test('reports progress, throttled', () async {
      final seen = <String>[];
      await run('shell', {
        'command': 'for i in \$(seq 1 40); do echo \$i; sleep 0.02; done',
        'cwd': dir.path,
      }, onProgress: seen.add);
      expect(seen.length, inInclusiveRange(2, 9));
      expect(seen.first, startsWith('1\n'));
    });

    test('timeout kills the process and its children', () async {
      final clock = Stopwatch()..start();
      final r = await shell('echo start; sleep 30 & sleep 30',
          more: {'timeout_seconds': 1});
      expect(clock.elapsed, lessThan(const Duration(seconds: 8)));
      expect(r.text,
          'start\n[timed out after 1 s, the process was killed]');
      expect(r.isError, isTrue);
      expect(sandbox.processes.single.killed, isTrue);
    });

    test('cancel kills the process', () async {
      final cancel = Completer<void>();
      final result = run('shell', {'command': 'sleep 30', 'cwd': dir.path},
          cancelled: cancel.future);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      cancel.complete();
      final r = await result.timeout(const Duration(seconds: 8));
      expect(r.text, '[stopped by the user]');
      expect(sandbox.processes.single.killed, isTrue);
    });

    test('a child that keeps the pipe does not hang the call', () async {
      final clock = Stopwatch()..start();
      final r = await shell('sleep 20 & echo done');
      expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
      expect(r.text, 'done\n[exit code: 0]');
      // Also when the child keeps writing.
      final noisy = await shell('(while :; do echo y; sleep 0.05; done) & '
          'echo done');
      expect(noisy.text, contains('done'));
      expect(clock.elapsed, lessThan(const Duration(seconds: 12)));
    });

    test('background returns at once with a pid and a log', () async {
      final clock = Stopwatch()..start();
      final r = await shell('echo "it\'s up"; sleep 30',
          more: {'background': true});
      expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
      final m = RegExp(r'pid (\d+), log (/tmp/\S+?)\.').firstMatch(r.text)!;
      final log = File(m[2]!);
      addTearDown(() {
        Process.runSync('kill', ['-KILL', '--', '-${m[1]}']);
        if (log.existsSync()) log.deleteSync();
      });
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(log.readAsStringSync(), "it's up\n");
      // Still alive, in a group of its own.
      expect(Process.runSync('kill', ['-0', '--', '-${m[1]}']).exitCode, 0);
    });

    test('a missing environment is an error for the model', () async {
      sandbox.failure = const SandboxException('Ubuntu не установлена.');
      final r = await shell('ls');
      expect(r.isError, isTrue);
      expect(r.text, contains('Ubuntu не установлена.'));
      final other = sandboxTools(UnsupportedSandbox(), '/x').first;
      final u = await other.run(
          {'command': 'ls'},
          ToolContext(
              cancelled: Completer<void>().future, onProgress: (_) {}));
      expect(u.isError, isTrue);
    });
  });

  group('files', () {
    String at(String name) => '${dir.path}/$name';

    test('writes over stdin, atomically, with odd names', () async {
      final path = at("new dir/it's \$(touch pwned) \"x\".txt");
      const content = 'line 1\n\$HOME `id` \'quoted\'\nпоследняя';
      final w = await run('write_file', {'path': path, 'content': content});
      expect(w.isError, isFalse, reason: w.text);
      expect(File(path).readAsStringSync(), content);
      expect(sandbox.commands.join(), isNot(contains('quoted')));
      expect(File('pwned').existsSync(), isFalse);
      expect(Directory(at('new dir')).listSync(), hasLength(1),
          reason: 'no temporary file is left');

      // The mode of an existing file stays, a link stays a link.
      Process.runSync('chmod', ['750', path]);
      Link(at('link')).createSync(path);
      await run('write_file', {'path': at('link'), 'content': ''});
      expect(File(path).readAsStringSync(), '');
      expect(FileSystemEntity.isLinkSync(at('link')), isTrue);
      expect(File(path).statSync().mode & 0x1FF, 0x1E8);
    });

    test('relative paths and directories', () async {
      final r = await run('write_file', {'path': dir.path, 'content': 'x'});
      expect(r.isError, isTrue);
      expect(r.text, contains('is a directory'));
      expect((await run('read_file', {'path': dir.path})).text,
          contains('is a directory'));
      expect((await run('read_file', {'path': at('none')})).isError, isTrue);
      expect((await run('read_file', {'path': '/dev/zero'})).isError, isTrue);
    });

    test('reads with line numbers, offset and limit', () async {
      File(at('a')).writeAsStringSync(
          '${List.generate(3000, (i) => 'r${i + 1}').join('\n')}\n');
      final all = await run('read_file', {'path': at('a')});
      expect(all.text, startsWith('     1\tr1\n     2\tr2\n'));
      expect(all.text, contains('  2000\tr2000\n'));
      expect(all.text, endsWith('continue with offset 2001]'));
      final part =
          await run('read_file', {'path': at('a'), 'offset': 10, 'limit': 2});
      expect(part.text,
          '    10\tr10\n    11\tr11\n'
          '[more lines follow: continue with offset 12]');
      final end = await run('read_file', {'path': at('a'), 'offset': 3000});
      expect(end.text, '  3000\tr3000\n');
      final past = await run('read_file', {'path': at('a'), 'offset': 4000});
      expect(past.text, contains('fewer than 4000 lines'));

      File(at('long')).writeAsStringSync('${'ы' * 100000}\n' * 40);
      final long = await run('read_file', {'path': at('long')});
      expect(long.text, contains('[line cut]'));
      expect(long.text.length, lessThan(30000));
      expect(long.text, contains('continue with offset'));
    });

    test('refuses binary, shows only JPEG', () async {
      File(at('bin')).writeAsBytesSync([1, 2, 0, 3]);
      final bin = await run('read_file', {'path': at('bin')});
      expect(bin.isError, isTrue);
      expect(bin.text, contains('binary file of 4 bytes'));

      File(at('p.png')).writeAsBytesSync([0x89, 0x50, 0x4E, 0x47, 0, 0]);
      final png = await run('read_file', {'path': at('p.png')});
      expect(png.text, contains('PNG image'));
      expect(png.images, isEmpty);

      File(at('p.jpg')).writeAsBytesSync(_jpegWithExif());
      final jpg = await run('read_file', {'path': at('p.jpg')});
      final image = jpg.images.single;
      expect((image.width, image.height), (3, 2));
      expect(latin1.decode(image.bytes), isNot(contains('SECRET')));
      expect(jpegImage(image.bytes), isNotNull);
    });

    test('edits only an unambiguous match', () async {
      File(at('e')).writeAsStringSync('a b a\n');
      Future<ToolOutput> edit(String from, String to, {bool all = false}) =>
          run('edit_file', {
            'path': at('e'),
            'old_text': from,
            'new_text': to,
            if (all) 'replace_all': true,
          });
      expect((await edit('z', 'y')).text, contains('was not found'));
      expect((await edit('a', 'c')).text, contains('occurs 2 times'));
      expect(File(at('e')).readAsStringSync(), 'a b a\n');
      expect((await edit('b', r'$1 \n')).isError, isFalse);
      expect(File(at('e')).readAsStringSync(), 'a \$1 \\n a\n');
      expect((await edit('a', 'c', all: true)).text, contains('2 places'));
      expect(File(at('e')).readAsStringSync(), 'c \$1 \\n c\n');

      // CRLF files and a byte order mark survive.
      File(at('e')).writeAsBytesSync(
          [0xEF, 0xBB, 0xBF, ...utf8.encode('one\r\ntwo\r\n')]);
      expect((await edit('one\ntwo', 'three\nfour')).isError, isFalse);
      expect(File(at('e')).readAsBytesSync(),
          [0xEF, 0xBB, 0xBF, ...utf8.encode('three\r\nfour\r\n')]);

      File(at('e')).writeAsBytesSync([0xFF, 0x61]);
      expect((await edit('a', 'b')).text, contains('not UTF-8'));
    });

    test('quote keeps any value one word', () {
      for (final v in ["a'b", r'$(x) `y` \', '"', 'a\nb', '-n']) {
        final r = Process.runSync(
            'bash', ['-c', 'printf %s ${quote(v)}']);
        expect(r.stdout, v);
      }
    });
  });
}
