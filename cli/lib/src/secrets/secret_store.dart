// Where hqplugin keeps the random secret that unlocks an author's encrypted
// key files: the system keychain (macOS Keychain, Windows Credential Manager,
// the Secret Service on Linux).
//
// Only that short secret goes in, never a private key: Windows limits an entry
// to 2560 bytes and an ML-DSA-65 key is larger, and the key files stay ordinary
// PEM files that openssl reads.
import 'dart:io';

import 'package:hqplugin/src/secrets/linux_secret_service.dart';
import 'package:hqplugin/src/secrets/macos_keychain.dart';
import 'package:hqplugin/src/secrets/windows_credentials.dart';

/// The service name every entry is filed under.
const String kSecretService = 'com.hellohq.hqplugin';

/// What a person sees beside the entry in their keychain app.
const String kSecretLabel = 'HelloHQ plugin author key';

/// The system keychain could not be used. Messages never contain the secret.
class SecretStoreException implements Exception {
  const SecretStoreException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract interface class SecretStore {
  /// The keychain's name, for messages.
  String get name;

  /// Saves [secret] as the new entry [id].
  Future<void> write(String id, String secret);

  /// The secret of entry [id], or null when there is no such entry.
  Future<String?> read(String id);

  /// Removes entry [id]; no error when it does not exist.
  Future<void> delete(String id);
}

/// The keychain of the system this runs on.
SecretStore systemSecretStore() {
  if (Platform.isMacOS) return MacOsKeychain();
  if (Platform.isWindows) return WindowsCredentialStore();
  return LinuxSecretService();
}
