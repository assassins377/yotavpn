import 'dart:io';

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

/// Some backends already read every key in the app's store for a single
/// lookup. Allow them to return just the requested entries in one trip.
abstract interface class BatchSecretStore implements SecretStore {
  Future<Map<String, String>> readMany(Iterable<String> keys);
}

SecretStore platformSecretStore() => Platform.isLinux
    ? const LinuxSecretStore()
    : const PlatformSecretStore();

/// flutter_secure_storage_linux 3.0.3 parses the entire app keyring JSON
/// for each read. Never keep a snapshot across loads or expose unrelated keys.
class LinuxSecretStore extends PlatformSecretStore implements BatchSecretStore {
  const LinuxSecretStore({super.storage});

  @override
  Future<Map<String, String>> readMany(Iterable<String> keys) async {
    final values = await storage.readAll();
    return {for (final key in keys) key: ?values[key]};
  }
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
