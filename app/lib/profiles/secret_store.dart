import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Key/value storage for credentials (UUIDs, passwords). Implementations keep
/// the values encrypted by the platform: Android Keystore, Windows
/// Credential/DPAPI, Linux libsecret (GNOME Keyring / KWallet).
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// [SecretStore] backed by `flutter_secure_storage`.
class PlatformSecretStore implements SecretStore {
  // Default AndroidOptions(): AES-GCM with an RSA-OAEP wrapped key in the
  // Android Keystore (the old encryptedSharedPreferences switch was removed in
  // flutter_secure_storage 11).
  const PlatformSecretStore({this.storage = const FlutterSecureStorage(aOptions: AndroidOptions())});

  final FlutterSecureStorage storage;

  @override
  Future<String?> read(String key) => storage.read(key: key);

  @override
  Future<void> write(String key, String value) => storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => storage.delete(key: key);
}

/// In-memory [SecretStore] for unit tests and development. Can simulate a
/// broken secure storage.
class MemorySecretStore implements SecretStore {
  final Map<String, String> values = {};
  bool failReads = false;
  bool failWrites = false;

  @override
  Future<String?> read(String key) async {
    if (failReads) throw StateError('secret store unavailable (read)');
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (failWrites) throw StateError('secret store unavailable (write)');
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (failWrites) throw StateError('secret store unavailable (delete)');
    values.remove(key);
  }
}
