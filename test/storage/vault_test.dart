import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/storage/secure_vault.dart';

const _cheap = Argon2Params(memoryKiB: 64, iterations: 1);

/// Fails the n-th mutation and every one after it, like a killed process.
class _CrashingStore extends InMemorySecretStore {
  int? mutationsLeft;

  void _mutate() {
    final left = mutationsLeft;
    if (left == null) return;
    if (left == 0) throw StateError('crash');
    mutationsLeft = left - 1;
  }

  @override
  Future<void> write(String key, String value) async {
    _mutate();
    await super.write(key, value);
  }

  @override
  Future<void> delete(String key) async {
    _mutate();
    await super.delete(key);
  }
}

void main() {
  late Directory dir;
  late _CrashingStore store;
  final vaults = <SecureVault>[];

  SecureVault vault({Argon2Params kdf = _cheap}) {
    final v = SecureVault(store: store, directory: () async => dir, kdf: kdf);
    vaults.add(v);
    return v;
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vault');
    store = _CrashingStore();
  });
  tearDown(() async {
    store.mutationsLeft = null;
    for (final v in vaults) {
      await v.wipe();
    }
    vaults.clear();
    dir.deleteSync(recursive: true);
  });

  File db() => File('${dir.path}/${SecureVault.databaseName}');
  Map<String, Object?> record() =>
      (jsonDecode(store.values.values.single) as Map).cast<String, Object?>();
  Future<void> addChat(Vault v, String id) =>
      v.repository!.saveConversation(Conversation(
          id: id,
          title: id,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026)));
  Future<List<String>> chats(Vault v) async =>
      [for (final c in await v.repository!.conversations()) c.id];
  final corrupted = throwsA(isA<VaultCorruptedException>());
  final wrong = throwsA(isA<WrongPassphraseException>());

  test('first launch creates key and database; data persists', () async {
    final v = vault();
    await v.initialize();
    expect(v.status, VaultStatus.open);
    expect(record()['mode'], 'plain');
    expect(record()['pending'], isNull);
    await addChat(v, 'a');
    await v.lock(); // No-op without a passphrase.
    expect(v.repository, isNotNull);
    final again = vault();
    await again.initialize();
    expect(await chats(again), ['a']);
  });

  test('passphrase set, lock, unlock, change, remove', () async {
    final v = vault();
    await v.initialize();
    await addChat(v, 'a');
    final dek = record()['dek']! as String;
    final before = db().readAsBytesSync();

    await v.setPassphrase('пароль один');
    expect(v.status, VaultStatus.unlocked);
    expect(record()['mode'], 'argon2id');
    expect(store.values.values.join(), isNot(contains(dek)));
    expect(db().readAsBytesSync(), before);

    final old = v.repository!;
    await v.lock();
    expect(v.status, VaultStatus.locked);
    expect(v.repository, isNull);
    await expectLater(old.conversations(), throwsA(isA<StorageException>()));
    await expectLater(v.setPassphrase('x'), throwsA(isA<StorageException>()));
    await expectLater(v.unlock('пароль два'), wrong);
    expect(v.status, VaultStatus.locked);
    await v.unlock('пароль один');
    expect(await chats(v), ['a']);

    await v.setPassphrase('second');
    final restarted = vault();
    await restarted.initialize();
    expect(restarted.status, VaultStatus.locked);
    await expectLater(restarted.unlock('пароль один'), wrong);
    await restarted.unlock('second');
    expect(await chats(restarted), ['a']);

    await restarted.removePassphrase();
    expect(restarted.status, VaultStatus.open);
    expect(record()['dek'], dek);
    final plain = vault();
    await plain.initialize();
    expect(plain.status, VaultStatus.open);
    expect(await chats(plain), ['a']);
  });

  test('default Argon2id parameters work and are stored', () async {
    final v = vault(kdf: const Argon2Params());
    await v.initialize();
    await v.setPassphrase('pass');
    expect([record()['m'], record()['t'], record()['p']], [19456, 2, 1]);
    await v.lock();
    await v.unlock('pass');
    expect(v.status, VaultStatus.unlocked);
  });

  test('concurrent operations are serialised', () async {
    final v = vault();
    await Future.wait([v.initialize(), v.initialize()]);
    await Future.wait([v.setPassphrase('p'), v.lock(), v.unlock('p')]);
    expect(v.status, VaultStatus.unlocked);
    await Future.wait([v.lock(), v.unlock('p'), v.removePassphrase()]);
    expect(v.status, VaultStatus.open);
  });

  test('a crash at any point of a re-wrap leaves a usable key', () async {
    var v = vault();
    await v.initialize();
    await addChat(v, 'a');
    String? passphrase;
    for (final next in ['one', 'two', null, 'three']) {
      // A re-wrap is a write then a delete: die before each, then survive.
      for (var survive = 0; survive < 3; survive++) {
        final from = passphrase;
        if (from == null && next == null) continue;
        store.mutationsLeft = survive;
        try {
          next == null
              ? await v.removePassphrase()
              : await v.setPassphrase(next);
        } on StateError {
          // Simulated process death.
        }
        store.mutationsLeft = null;
        // The new record counts as soon as it has been written.
        passphrase = survive == 0 ? from : next;
        v = vault();
        await v.initialize();
        if (v.status == VaultStatus.locked) await v.unlock(passphrase!);
        expect(v.status == VaultStatus.open, passphrase == null);
        expect(await chats(v), ['a']);
        expect(store.values, hasLength(1));
      }
    }
  });

  test('a crash during first launch is recovered', () async {
    for (var survive = 0; survive < 3; survive++) {
      store.mutationsLeft = survive;
      try {
        await vault().initialize();
      } on StateError {
        // Simulated process death.
      }
      store.mutationsLeft = null;
      final v = vault();
      await v.initialize();
      expect(v.status, VaultStatus.open);
      expect(await chats(v), isEmpty);
      await v.wipe();
    }
  });

  group('mismatch is reported, nothing is overwritten, wipe recovers', () {
    Future<void> expectCorrupted() async {
      final bytes = db().existsSync() ? db().readAsBytesSync() : null;
      final keys = Map.of(store.values);
      final v = vault();
      await expectLater(v.initialize(), corrupted);
      expect(v.repository, isNull);
      expect(db().existsSync() ? db().readAsBytesSync() : null, bytes);
      expect(store.values, keys);
      await v.wipe();
      expect(v.status, VaultStatus.open);
      expect(await chats(v), isEmpty);
    }

    Future<void> seed([String? passphrase]) async {
      final v = vault();
      await v.initialize();
      await addChat(v, 'a');
      if (passphrase != null) await v.setPassphrase(passphrase);
      // Close without destroying anything.
      await v.lock();
      vaults.remove(v);
    }

    test('key record missing', () async {
      await seed('p');
      store.values.clear();
      await expectCorrupted();
    });

    test('database missing', () async {
      await seed('p');
      db().deleteSync();
      await expectCorrupted();
    });

    test('key record unreadable', () async {
      await seed('p');
      store.values.updateAll((_, _) => '{"gen":1,"v":1,"mode":"plain"}');
      await expectCorrupted();
    });

    test('database is not the one for this key', () async {
      await seed('p');
      store.values
        ..clear()
        ..[KeyRecordStore.slots.first] = jsonEncode({
          'v': 1,
          'gen': 1,
          'mode': 'plain',
          'dek': base64Encode(List.filled(32, 7)),
        });
      await expectCorrupted();
    });
  });

  test('wipe destroys key, passphrase and data', () async {
    final v = vault();
    await v.initialize();
    await addChat(v, 'a');
    final dek = record()['dek'];
    await v.setPassphrase('p');
    await v.lock();
    File('${db().path}-journal').writeAsStringSync('leftover');
    await v.wipe();
    expect(v.status, VaultStatus.open);
    expect(await chats(v), isEmpty);
    expect(record()['dek'], isNot(dek));
    expect(File('${db().path}-journal').existsSync(), isFalse);
  });
}
