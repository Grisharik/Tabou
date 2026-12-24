import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Minimal key-value view of the OS keystore.
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class FlutterSecretStore implements SecretStore {
  FlutterSecretStore([this._storage = _defaultStorage]);

  static const _defaultStorage = FlutterSecureStorage(
    // Never iCloud-synchronised, never restored to another device.
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
      synchronizable: false,
    ),
    // The data protection keychain needs a signing team; the login keychain
    // also works in local builds.
    mOptions: MacOsOptions(
      usesDataProtectionKeychain: false,
      accessibility: KeychainAccessibility.unlocked_this_device,
      synchronizable: false,
    ),
    // The plugin's default erases entries it fails to read, which would
    // destroy the database key.
    aOptions: AndroidOptions(resetOnError: false, migrateWithBackup: true),
  );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// For tests.
class InMemorySecretStore implements SecretStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}
