import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../core/contracts.dart';
import '../l10n/l10n.dart';
import 'secret_store.dart';
import 'storage_exceptions.dart';

/// Argon2id cost. The default is the OWASP minimum recommendation.
class Argon2Params {
  const Argon2Params(
      {this.memoryKiB = 19456, this.iterations = 2, this.parallelism = 1});
  final int memoryKiB;
  final int iterations;
  final int parallelism;
}

Uint8List randomBytes(int length) {
  final random = Random.secure();
  return Uint8List.fromList(
      List.generate(length, (_) => random.nextInt(256)));
}

/// What the keystore holds: either the data key itself or the data key sealed
/// with a key derived from the passphrase.
sealed class KeyRecord {
  const KeyRecord();

  Map<String, Object?> toJson();

  static KeyRecord fromJson(Map<String, Object?> j) {
    if (j['v'] != 1) throw const FormatException('unknown key record version');
    Uint8List bytes(String name) => base64Decode(j[name]! as String);
    switch (j['mode']) {
      case 'plain':
        final dek = bytes('dek');
        if (dek.length != 32) throw const FormatException('bad key length');
        return PlainKeyRecord(dek, pending: j['pending'] == true);
      case 'argon2id':
        return WrappedKeyRecord(
          params: Argon2Params(
            memoryKiB: j['m']! as int,
            iterations: j['t']! as int,
            parallelism: j['p']! as int,
          ),
          salt: bytes('salt'),
          box: SecretBox(bytes('ct'),
              nonce: bytes('nonce'), mac: Mac(bytes('mac'))),
        );
      default:
        throw const FormatException('unknown key record mode');
    }
  }
}

class PlainKeyRecord extends KeyRecord {
  const PlainKeyRecord(this.dek, {this.pending = false});
  final Uint8List dek;

  /// The database for this key may not have been created yet.
  final bool pending;

  @override
  Map<String, Object?> toJson() => {
        'v': 1,
        'mode': 'plain',
        'dek': base64Encode(dek),
        if (pending) 'pending': true,
      };
}

class WrappedKeyRecord extends KeyRecord {
  const WrappedKeyRecord(
      {required this.params, required this.salt, required this.box});
  final Argon2Params params;
  final Uint8List salt;
  final SecretBox box;

  static Future<WrappedKeyRecord> seal(
      Uint8List dek, String passphrase, Argon2Params params) async {
    final salt = randomBytes(16);
    final box = await AesGcm.with256bits().encrypt(dek,
        secretKey: await _deriveKek(passphrase, salt, params));
    return WrappedKeyRecord(params: params, salt: salt, box: box);
  }

  /// Throws [WrongPassphraseException].
  Future<Uint8List> open(String passphrase) async {
    final kek = await _deriveKek(passphrase, salt, params);
    try {
      return Uint8List.fromList(
          await AesGcm.with256bits().decrypt(box, secretKey: kek));
    } on SecretBoxAuthenticationError {
      throw const WrongPassphraseException();
    }
  }

  @override
  Map<String, Object?> toJson() => {
        'v': 1,
        'mode': 'argon2id',
        'm': params.memoryKiB,
        't': params.iterations,
        'p': params.parallelism,
        'salt': base64Encode(salt),
        'nonce': base64Encode(box.nonce),
        'ct': base64Encode(box.cipherText),
        'mac': base64Encode(box.mac.bytes),
      };
}

// Top level so the isolate closure captures only its arguments.
Future<SecretKey> _deriveKek(
    String passphrase, Uint8List salt, Argon2Params params) async {
  final bytes = await Isolate.run(() async {
    final key = await Argon2id(
      memory: params.memoryKiB,
      iterations: params.iterations,
      parallelism: params.parallelism,
      hashLength: 32,
    ).deriveKey(secretKey: SecretKey(utf8.encode(passphrase)), nonce: salt);
    return key.extractBytes();
  });
  return SecretKey(bytes);
}

/// Crash-safe storage of the [KeyRecord] in two keystore slots: a new record is
/// written to the free slot and read back before the old one is deleted, so the
/// only usable copy of the data key is never overwritten.
class KeyRecordStore {
  KeyRecordStore(this._store);

  static const slots = ['tabou.key.0', 'tabou.key.1'];

  final SecretStore _store;
  int? _slot;
  int _generation = 0;

  /// The newest record, or null when nothing is stored. Removes a superseded
  /// one left behind by a crash (it may still hold the unwrapped key).
  Future<KeyRecord?> load() async {
    _slot = null;
    _generation = 0;
    KeyRecord? newest;
    final present = <int>[];
    for (var i = 0; i < slots.length; i++) {
      final raw = await _store.read(slots[i]);
      if (raw == null || raw.isEmpty) continue;
      present.add(i);
      try {
        final json = (jsonDecode(raw) as Map).cast<String, Object?>();
        final generation = json['gen']! as int;
        final record = KeyRecord.fromJson(json);
        if (newest == null || generation > _generation) {
          newest = record;
          _generation = generation;
          _slot = i;
        }
      } on Object catch (e) {
        // Malformed JSON, wrong types or base64.
        if (e is! FormatException && e is! TypeError) rethrow;
      }
    }
    if (newest == null) {
      if (present.isEmpty) return null;
      throw VaultCorruptedException(tr('The encryption key record is '
          'damaged.'));
    }
    for (final i in present) {
      if (i != _slot) await _store.delete(slots[i]);
    }
    return newest;
  }

  /// [committed] runs once the new record is durable, before the old one is
  /// removed.
  Future<void> save(KeyRecord record, {void Function()? committed}) async {
    final old = _slot;
    final next = old == null ? 0 : 1 - old;
    final raw = jsonEncode({...record.toJson(), 'gen': _generation + 1});
    await _store.write(slots[next], raw);
    if (await _store.read(slots[next]) != raw) {
      throw StorageException(
          tr('The system key store did not save the record.'));
    }
    _slot = next;
    _generation++;
    committed?.call();
    if (old != null) await _store.delete(slots[old]);
  }

  Future<void> clear() async {
    for (final slot in slots) {
      await _store.delete(slot);
    }
    _slot = null;
    _generation = 0;
  }
}
