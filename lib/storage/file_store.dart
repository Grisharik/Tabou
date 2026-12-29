import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/models.dart';
import '../l10n/l10n.dart';
import 'key_record.dart';
import 'storage_exceptions.dart';

const _partSize = 1 << 20;
const _commitEvery = 16;

StorageException storageError(SqliteException e) => StorageException(
    e.resultCode == 13
        ? tr('Not enough space on the phone.')
        : tr('Storage error (code {0}).', [e.extendedResultCode]));

String hexKey(Uint8List key) =>
    [for (final b in key) b.toRadixString(16).padLeft(2, '0')].join();

class FileStore {
  FileStore(this.folder);
  final Directory folder;

  final _pending = <String>{};

  File _file(String id) => File(p.join(folder.path, '$id.db'));

  static Database _open(File file, Uint8List key, OpenMode mode) {
    final db = sqlite3.open(file.path, mode: mode);
    try {
      if (db.select('PRAGMA cipher').isEmpty) {
        throw EncryptionUnavailableException();
      }
      db.execute('PRAGMA key = "x\'${hexKey(key)}\'"');
      db.execute('PRAGMA temp_store = MEMORY');
      return db;
    } catch (_) {
      db.close();
      rethrow;
    }
  }

  Future<StoredFile> write(Stream<Uint8List> data) async {
    final id = hexKey(randomBytes(16));
    final key = randomBytes(32);
    _pending.add(id);
    Database? db;
    var done = false;
    try {
      folder.createSync(recursive: true);
      final to = db = _open(_file(id), key, OpenMode.readWriteCreate);
      to
        ..execute('PRAGMA journal_mode = MEMORY')
        ..execute('CREATE TABLE parts(position INTEGER PRIMARY KEY, '
            'data BLOB NOT NULL)')
        ..execute('BEGIN');
      final insert =
          to.prepare('INSERT INTO parts(position, data) VALUES(?, ?)');
      var size = 0, count = 0;
      var head = Uint8List(0);
      try {
        await for (final chunk in data) {
          for (var at = 0; at < chunk.length; at += _partSize) {
            final end = at + _partSize;
            final part = Uint8List.sublistView(
                chunk, at, end < chunk.length ? end : chunk.length);
            insert.execute([count, part]);
            if (count == 0) head = Uint8List.fromList(part);
            size += part.length;
            if (++count % _commitEvery == 0) {
              to
                ..execute('COMMIT')
                ..execute('BEGIN');
            }
            await Future<void>.delayed(Duration.zero);
          }
        }
      } finally {
        insert.close();
      }
      to.execute('COMMIT');
      done = true;
      return StoredFile(id: id, key: key, size: size, head: head);
    } on SqliteException catch (e) {
      throw storageError(e);
    } on FileSystemException {
      throw StorageException(tr('Not enough space on the phone.'));
    } finally {
      db?.close();
      if (!done) discard(id);
    }
  }

  Stream<Uint8List>? read(String id, Uint8List key) {
    final file = _file(id);
    return file.existsSync() ? _read(file, key) : null;
  }

  static Stream<Uint8List> _read(File file, Uint8List key) async* {
    Database? db;
    try {
      final from = db = _open(file, key, OpenMode.readOnly);
      for (var i = 0;; i++) {
        final rows =
            from.select('SELECT data FROM parts WHERE position = ?', [i]);
        if (rows.isEmpty) return;
        yield rows.first['data'] as Uint8List;
        await Future<void>.delayed(Duration.zero);
      }
    } on SqliteException catch (e) {
      throw storageError(e);
    } finally {
      db?.close();
    }
  }

  void linked(String id) => _pending.remove(id);

  void discard(String id) {
    _pending.remove(id);
    _delete(_file(id));
  }

  void keepOnly(Set<String> ids) {
    if (!folder.existsSync()) return;
    for (final file in folder.listSync().whereType<File>()) {
      final id = p.basename(file.path).split('.').first;
      if (!ids.contains(id) && !_pending.contains(id)) _delete(file);
    }
  }

  static void _delete(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      return;
    }
  }
}
