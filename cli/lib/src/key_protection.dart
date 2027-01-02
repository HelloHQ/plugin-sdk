// How an author's private keys are protected at rest.
//
// The two PEM files in a key directory are always encrypted (see
// OpenSslTool.encryptKey). What opens them is either
//   keychain    a random 256-bit secret kept in the system keychain, or
//   passphrase  one the author types, for a machine without a keychain, for CI
//               and for backups.
// `key-protection.json` beside the keys says which; it holds no secret.
//
// Keys made by hqplugin 0.1 are unencrypted. They still sign, with a warning,
// until `hqplugin keys protect` encrypts them.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:hqplugin/src/author_signing.dart';
import 'package:hqplugin/src/secrets/secret_store.dart';
import 'package:path/path.dart' as p;

const String kKeyProtectionFile = 'key-protection.json';

/// The shortest passphrase accepted for a new key file.
const int kMinPassphraseLength = 12;
const int _maxPassphraseLength = 512;

enum KeyProtectionKind { keychain, passphrase }

/// The parsed `key-protection.json`.
class KeyProtection {
  const KeyProtection.keychain(String this.id)
    : kind = KeyProtectionKind.keychain;
  const KeyProtection.passphrase()
    : kind = KeyProtectionKind.passphrase,
      id = null;

  final KeyProtectionKind kind;

  /// The keychain entry, for [KeyProtectionKind.keychain].
  final String? id;

  static final RegExp _id = RegExp(r'^[0-9a-f]{32}$');

  static String _path(String keyDir) => p.join(keyDir, kKeyProtectionFile);

  /// What [keyDir] says, or null when it has no such file (keys from 0.1, or
  /// PEM files the author made with openssl).
  static KeyProtection? read(String keyDir) {
    final file = File(_path(keyDir));
    if (!file.existsSync()) return null;
    Object? json;
    try {
      json = jsonDecode(file.readAsStringSync());
    } on FormatException {
      // Refused below.
    }
    if (json is Map && json['version'] == 1) {
      final id = json['keychain_entry'];
      switch (json['protection']) {
        case 'passphrase':
          return const KeyProtection.passphrase();
        case 'keychain' when id is String && _id.hasMatch(id):
          return KeyProtection.keychain(id);
      }
    }
    throw SignerException(
      65,
      '${file.path} is not one this hqplugin understands; a newer hqplugin may '
      'have written it.',
    );
  }

  /// Writes the file whole, over any earlier one.
  void write(String keyDir) {
    final json = const JsonEncoder.withIndent('  ').convert({
      'version': 1,
      'protection': kind.name,
      if (id != null) 'keychain_entry': id,
    });
    File('${_path(keyDir)}.new')
      ..writeAsStringSync('$json\n', flush: true)
      ..renameSync(_path(keyDir));
  }
}

/// Asks a person for a passphrase without showing it. Null: nobody to ask.
typedef PassphrasePrompt = Future<String?> Function(String question);

/// Standard input by line, kept because it can be listened to only once.
StreamIterator<String>? _typed;

Future<String?> promptOnTerminal(String question) async {
  // Not stderr.hasTerminal: that is false for a terminal of unknown size.
  if (!stdin.hasTerminal || stdioType(stderr) != StdioType.terminal) {
    return null;
  }
  final echo = stdin.echoMode;
  void restore() {
    stdin.echoMode = echo;
    stderr.writeln();
  }

  // Ctrl-C must not leave the terminal without echo.
  final signals = [
    for (final (signal, code) in [
      (ProcessSignal.sigint, 130),
      if (!Platform.isWindows) (ProcessSignal.sigterm, 143),
    ])
      signal.watch().listen((_) {
        restore();
        exit(code);
      }),
  ];
  try {
    stdin.echoMode = false;
    stderr.write(question);
    final typed = _typed ??= StreamIterator(
      stdin.transform(systemEncoding.decoder).transform(const LineSplitter()),
    );
    return await typed.moveNext() ? typed.current : null;
  } finally {
    restore();
    for (final s in signals) {
      await s.cancel();
    }
  }
}

/// Lets go of standard input, which otherwise keeps the program running.
Future<void> endPrompts() async => _typed?.cancel();

/// Where passphrases and keychain secrets come from in one run.
class KeySecrets {
  KeySecrets({
    required Map<String, String> environment,
    String? passphraseFile,
    SecretStore? store,
    this.prompt = promptOnTerminal,
  }) : passphraseFile =
           passphraseFile ?? environment['HQPLUGIN_AUTHOR_KEY_PASSPHRASE_FILE'],
       store = store ?? systemSecretStore();

  /// A file whose first line is the passphrase. There is deliberately no
  /// environment variable with the passphrase itself: every program hqplugin
  /// starts would inherit it.
  final String? passphraseFile;
  final SecretStore store;
  final PassphrasePrompt prompt;

  /// The passphrase that opens the encrypted keys in [keyDir].
  Future<String> unlock(String keyDir) async {
    final protection = KeyProtection.read(keyDir);
    if (protection?.kind != KeyProtectionKind.keychain) {
      final passphrase =
          _fromFile(passphraseFile) ??
          await prompt('Passphrase for the keys in $keyDir: ');
      if (passphrase == null || passphrase.isEmpty) {
        throw SignerException(
          66,
          'the keys in $keyDir need a passphrase. Run this in a terminal, or '
          r'pass --passphrase-file <file> (or $HQPLUGIN_AUTHOR_KEY_PASSPHRASE_FILE).',
        );
      }
      return passphrase;
    }
    final String? secret;
    try {
      secret = await store.read(protection!.id!);
    } on SecretStoreException catch (ex) {
      throw SignerException(66, '$ex.');
    }
    if (secret == null) {
      throw SignerException(
        66,
        '${store.name} gave no entry for the keys in $keyDir, so they cannot '
        'be opened. If it is locked, unlock it and try again. Key files copied '
        'from another computer or account need the backup made by `hqplugin '
        'keys export`.',
      );
    }
    return secret;
  }

  /// Chooses how new key files in a directory are protected and returns the
  /// secret to encrypt them with. [kind] null: the keychain, or a passphrase
  /// when there is none or [newPassphraseFile] is given. A keychain entry is
  /// saved, and read back, before this returns.
  Future<NewProtection> create(
    KeyProtectionKind? kind, {
    String? newPassphraseFile,
    required StringSink notes,
  }) async {
    final wanted =
        kind ??
        (newPassphraseFile != null
            ? KeyProtectionKind.passphrase
            : KeyProtectionKind.keychain);
    if (wanted == KeyProtectionKind.keychain) {
      final id = [
        for (final b in base64Url.decode('${newKeySecret()}=').take(16))
          b.toRadixString(16).padLeft(2, '0'),
      ].join();
      final secret = newKeySecret();
      try {
        await store.write(id, secret);
        if (await store.read(id) != secret) {
          throw SecretStoreException(
            'could not use ${store.name}: it did not return what was saved',
          );
        }
        return NewProtection(KeyProtection.keychain(id), secret, store);
      } on SecretStoreException catch (ex) {
        await _forget(id);
        if (kind != null) throw SignerException(69, '$ex.');
        notes.writeln('keys: $ex. Using a passphrase instead.');
      }
    }
    return NewProtection(
      const KeyProtection.passphrase(),
      await _newPassphrase(newPassphraseFile),
      null,
    );
  }

  Future<void> _forget(String id) async {
    try {
      await store.delete(id);
    } on SecretStoreException {
      // It was most likely never saved.
    }
  }

  Future<String> _newPassphrase(String? file) async {
    final fromFile = _fromFile(file);
    if (fromFile != null) {
      final problem = passphraseProblem(fromFile);
      if (problem != null) {
        throw SignerException(65, 'the passphrase in $file $problem.');
      }
      return fromFile;
    }
    final first = await prompt(
      'New passphrase for the keys (at least $kMinPassphraseLength characters): ',
    );
    if (first == null) {
      throw const SignerException(
        69,
        'no way to protect the keys: there is no usable keychain and no '
        'terminal to ask for a passphrase. Pass --new-passphrase-file <file>. '
        'Unencrypted keys are not written.',
      );
    }
    final problem = passphraseProblem(first);
    if (problem != null) {
      throw SignerException(65, 'the passphrase $problem.');
    }
    if (await prompt('Same passphrase again: ') != first) {
      throw const SignerException(65, 'the two passphrases differ.');
    }
    return first;
  }

  static String? _fromFile(String? path) {
    if (path == null || path.isEmpty) return null;
    final String text;
    try {
      text = File(path).readAsStringSync();
    } on FileSystemException catch (ex) {
      throw SignerException(
        66,
        'could not read the passphrase file $path: '
        '${ex.osError?.message ?? ex.message}',
      );
    }
    return const LineSplitter().convert(text).firstOrNull ?? '';
  }
}

/// Why [passphrase] is not accepted for new keys, or null. ASCII only, so the
/// same passphrase typed on another system is the same bytes.
String? passphraseProblem(String passphrase) {
  if (!RegExp(r'^[\x20-\x7e]*$').hasMatch(passphrase)) {
    return 'may only use printable ASCII characters';
  }
  if (passphrase.trim().length < kMinPassphraseLength) {
    return 'is shorter than $kMinPassphraseLength characters';
  }
  if (passphrase.length > _maxPassphraseLength) {
    return 'is longer than $_maxPassphraseLength characters';
  }
  return null;
}

/// The outcome of [KeySecrets.create].
class NewProtection {
  const NewProtection(this.protection, this.secret, this._store);

  final KeyProtection protection;
  final String secret;
  final SecretStore? _store;

  /// Takes the keychain entry back when the keys it was for were not written.
  Future<void> undo() async {
    final id = protection.id;
    if (id == null) return;
    try {
      await _store!.delete(id);
    } on SecretStoreException {
      // An entry that opens nothing is harmless.
    }
  }
}
