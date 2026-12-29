import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/contracts.dart';
import '../l10n/l10n.dart';
import 'key_record.dart';
import 'secret_store.dart';
import 'sqlite_chat_repository.dart';
import 'storage_exceptions.dart';

export 'key_record.dart' show Argon2Params, KeyRecordStore;
export 'secret_store.dart';
export 'storage_exceptions.dart';

/// Keeps the database key in the OS keystore, optionally sealed with a
/// passphrase.
///
/// [initialize] throws [VaultCorruptedException] when key and database do not
/// match; [wipe] recovers from that.
class SecureVault implements Vault {
  SecureVault({
    SecretStore? store,
    Future<Directory> Function()? directory,
    this.kdf = const Argon2Params(),
  })  : _records = KeyRecordStore(store ?? FlutterSecretStore()),
        _directory = directory ?? getApplicationSupportDirectory;

  static const databaseName = 'tabou.db';

  /// Cost used when a passphrase is set; unlocking uses the stored one.
  final Argon2Params kdf;

  final KeyRecordStore _records;
  final Future<Directory> Function() _directory;

  VaultStatus _status = VaultStatus.open;
  SqliteChatRepository? _repository;
  Uint8List? _dek;
  Future<void> _queue = Future.value();

  @override
  VaultStatus get status => _status;

  @override
  ChatRepository? get repository => _repository;

  Future<void> _serialized(Future<void> Function() action) {
    final result = _queue.then((_) => action());
    // A failed operation must not block the ones after it.
    _queue = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  @override
  Future<void> initialize() => _serialized(_initialize);

  Future<void> _initialize() async {
    if (_repository != null || _status == VaultStatus.locked) return;
    final file = await _databaseFile();
    final record = await _records.load();
    final exists = file.existsSync();
    switch (record) {
      case null:
        if (exists) {
          throw VaultCorruptedException(
              tr('The encryption key was not found, the history cannot be '
                  'opened.'));
        }
        final dek = randomBytes(32);
        // Marked pending so that a crash before the database exists is not
        // mistaken for a lost database.
        await _records.save(PlainKeyRecord(dek, pending: true));
        await _create(file, dek);
      case PlainKeyRecord(pending: true):
        await _create(file, record.dek);
      case PlainKeyRecord():
        _requireDatabase(exists);
        _open(file, record.dek);
        _status = VaultStatus.open;
      case WrappedKeyRecord():
        _requireDatabase(exists);
        _status = VaultStatus.locked;
    }
  }

  Future<void> _create(File file, Uint8List dek) async {
    await file.parent.create(recursive: true);
    _open(file, dek, create: true);
    try {
      await _records.save(PlainKeyRecord(dek));
    } catch (_) {
      _close();
      rethrow;
    }
    _status = VaultStatus.open;
  }

  void _requireDatabase(bool exists) {
    if (!exists) {
      throw VaultCorruptedException(
          tr('The database file was not found, although the encryption key '
              'is there.'));
    }
  }

  /// Takes ownership of [dek]: it is zeroed on close or if opening fails.
  void _open(File file, Uint8List dek, {bool create = false}) {
    try {
      _repository = SqliteChatRepository.open(file, dek, create: create);
    } catch (_) {
      dek.fillRange(0, dek.length, 0);
      rethrow;
    }
    _dek = dek;
  }

  void _close() {
    _repository?.close();
    _repository = null;
    _dek?.fillRange(0, _dek!.length, 0);
    _dek = null;
  }

  @override
  Future<void> unlock(String passphrase) => _serialized(() async {
        if (_status != VaultStatus.locked) return;
        final record = await _records.load();
        if (record is! WrappedKeyRecord) {
          throw VaultCorruptedException(
              tr('The encryption key record is missing or changed.'));
        }
        final dek = await record.open(passphrase);
        final file = await _databaseFile();
        _requireDatabase(file.existsSync());
        _open(file, dek);
        _status = VaultStatus.unlocked;
      });

  @override
  Future<bool> checkPassphrase(String passphrase) async {
    final record = await _records.load();
    if (record is! WrappedKeyRecord) return false;
    try {
      final dek = await record.open(passphrase);
      dek.fillRange(0, dek.length, 0);
      return true;
    } on WrongPassphraseException {
      return false;
    }
  }

  @override
  Future<void> lock() => _serialized(() async {
        if (_status != VaultStatus.unlocked) return;
        _close();
        _status = VaultStatus.locked;
      });

  @override
  Future<void> setPassphrase(String passphrase) => _serialized(() async {
        if (passphrase.isEmpty) throw ArgumentError('empty passphrase');
        final dek = _requireOpen();
        final record = await WrappedKeyRecord.seal(dek, passphrase, kdf);
        await _records.save(record,
            committed: () => _status = VaultStatus.unlocked);
      });

  @override
  Future<void> removePassphrase() => _serialized(() async {
        final dek = _requireOpen();
        if (_status == VaultStatus.open) return;
        await _records.save(PlainKeyRecord(Uint8List.fromList(dek)),
            committed: () => _status = VaultStatus.open);
      });

  Uint8List _requireOpen() =>
      _dek ?? (throw StorageException(tr('The storage is not open.')));

  @override
  Future<void> wipe() => _serialized(() async {
        _close();
        // Key first: whatever survives a crash from here on is unreadable.
        await _records.clear();
        final file = await _databaseFile();
        for (final suffix in const ['', '-wal', '-shm', '-journal']) {
          final part = File('${file.path}$suffix');
          if (part.existsSync()) await part.delete();
        }
        final files = SqliteChatRepository.filesFolder(file);
        if (files.existsSync()) await files.delete(recursive: true);
        _status = VaultStatus.open;
        await _initialize();
      });

  Future<File> _databaseFile() async =>
      File(p.join((await _directory()).path, databaseName));
}
