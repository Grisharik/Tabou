import '../l10n/l10n.dart';

/// Storage failures. [message] is translated and user-facing; it never carries
/// SQL, keys or chat contents.
class StorageException implements Exception {
  const StorageException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The key record and the database do not match (one is missing or unreadable,
/// or the key does not open the file). Nothing is overwritten; the only way
/// forward is `Vault.wipe()`.
class VaultCorruptedException extends StorageException {
  const VaultCorruptedException(super.message);
}

/// This build cannot encrypt the database, so it is not opened at all.
class EncryptionUnavailableException extends StorageException {
  EncryptionUnavailableException()
      : super(tr('Database encryption is not available in this build of '
          'the app.'));
}
