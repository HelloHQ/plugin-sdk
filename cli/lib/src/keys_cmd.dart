// `hqplugin keys generate | protect | export`: an author's hybrid key pair.
//
// A key directory holds `ed25519.pem` and `ml-dsa-65.pem` (private, encrypted;
// see key_protection.dart), `key-protection.json` and `public-keys.json`, the
// two raw public keys the registry enrollment (authors/<slug>.json
// `public_keys`) wants. openssl writes and reads the private keys; they
// never enter this process.
import 'dart:convert';
import 'dart:io';

import 'package:hqplugin/src/author_signing.dart';
import 'package:hqplugin/src/key_protection.dart';
import 'package:hqplugin/src/private_files.dart';
import 'package:path/path.dart' as p;

/// Held by `keys protect` while it works on a directory.
const String kKeyLockFile = '.hqplugin-lock';

const _keyFiles = [
  (HybridAlgorithm.ed25519, kEd25519KeyFile),
  (HybridAlgorithm.mlDsa65, kMlDsa65KeyFile),
];

/// What the three commands share: where output goes and how openssl runs.
class KeysContext {
  KeysContext({
    String? opensslPath,
    String? passphraseFile,
    Map<String, String>? environment,
    KeySecrets? secrets,
    StringSink? out_,
    StringSink? err_,
    OpenSslRunner runner = _runCommand,
    OpenSslStdinRunner stdinRunner = runWithStdin,
  }) : out = out_ ?? stdout,
       err = err_ ?? stderr,
       secrets =
           secrets ??
           KeySecrets(
             environment: environment ?? Platform.environment,
             passphraseFile: passphraseFile,
           ),
       tool = OpenSslTool(
         run: runner,
         runStdin: stdinRunner,
         executable: resolveOpenSslExecutable(
           opensslPath,
           environment ?? Platform.environment,
         ),
       );

  final StringSink out;
  final StringSink err;
  final KeySecrets secrets;
  final OpenSslTool tool;
}

/// Generates the key pair in [outDir]. Exit codes: 64 usage, 65 a key file
/// already exists (nothing is ever overwritten), [outDir] is not a directory or
/// the passphrase is not acceptable, 69 OpenSSL missing or too old or no way to
/// protect the keys, 70 an internal inconsistency.
Future<int> runKeysGenerate(
  KeysContext context, {
  required String? outDir,
  KeyProtectionKind? protection,
  String? newPassphraseFile,
}) => _run('keys generate', context, () async {
  if (outDir == null || outDir.isEmpty) {
    context.err.writeln('keys generate: --out <dir> is required.');
    return 64;
  }
  final dir = p.absolute(outDir);
  await context.tool.preflight();
  final made = await _createKeyDir(
    context,
    dir,
    protection,
    newPassphraseFile,
    (alg, path, secret) => context.tool.generateEncryptedKey(alg, path, secret),
  );
  final pubPath = p.join(dir, kPublicKeysFile);
  context.out
    ..writeln(
      'keys: wrote the private keys, encrypted. Never commit or share them:',
    )
    ..writeln('  ${p.join(dir, kEd25519KeyFile)}')
    ..writeln('  ${p.join(dir, kMlDsa65KeyFile)}')
    ..writeln('  ${_opensWith(context, made.protection)}')
    ..writeln()
    ..writeln(
      'keys: wrote the public keys to $pubPath. Put them in your '
      'registry enrollment (authors/<slug>.json, public_keys):',
    )
    ..write(made.publicKeysJson)
    ..writeln()
    ..writeln('Custody:')
    ..writeln(_backupAdvice(made.protection, dir))
    ..writeln(
      '  - If a key leaks, ask the registry to revoke your '
      'enrollment ("revoked": true in authors/<slug>.json).',
    )
    ..writeln()
    ..writeln(
      'Next: build your registry enrollment with `hqplugin keys enroll '
      '--keys $dir --slug <slug> --prefix <com.example.> '
      '--github-user <login>`, send it to '
      'https://github.com/HelloHQ/plugin-registry as a PR, then publish '
      'with `hqplugin publish --sign-key $dir`.',
    );
  return 0;
});

/// Copies the keys in [keysDir] to the new directory [outDir] under their own
/// protection: a backup (a passphrase, the default), or the restore of one
/// into this machine's keychain. Exit codes as [runKeysGenerate], and 66 when
/// the keys are missing or cannot be opened.
Future<int> runKeysExport(
  KeysContext context, {
  required String? keysDir,
  required String? outDir,
  KeyProtectionKind protection = KeyProtectionKind.passphrase,
  String? newPassphraseFile,
}) => _run('keys export', context, () async {
  if (keysDir == null || keysDir.isEmpty || outDir == null || outDir.isEmpty) {
    context.err.writeln(
      'keys export: --keys <dir> and --out <dir> are required.',
    );
    return 64;
  }
  final from = p.absolute(keysDir);
  final dir = p.absolute(outDir);
  final tool = context.tool;
  final signer = await OpenSslHybridSigner.open(
    tool,
    from,
    unlock: context.secrets.unlock,
  );
  final oldSecret = tool.keyPassphrase;
  final made = await _createKeyDir(
    context,
    dir,
    protection,
    newPassphraseFile,
    (alg, path, secret) => tool.encryptKey(
      alg == HybridAlgorithm.ed25519
          ? signer.ed25519KeyPath
          : signer.mlDsa65KeyPath,
      path,
      passphrase: secret,
      fromPassphrase: oldSecret,
    ),
    expected: signer.publicKeys,
  );
  context.out
    ..writeln('keys: copied the keys in $from to $dir.')
    ..writeln('  ${_opensWith(context, made.protection)}');
  if (made.protection.kind == KeyProtectionKind.passphrase) {
    context.out.writeln(
      '  Keep this copy offline. Anyone with it and the passphrase can sign '
      'as you.',
    );
  }
  return 0;
});

/// Encrypts the unencrypted keys in [keysDir] in place. Each file is replaced
/// only after its encrypted copy opens to the same public key, and a run that
/// stops half way is finished by running it again. Exit codes as
/// [runKeysExport].
Future<int> runKeysProtect(
  KeysContext context, {
  required String? keysDir,
  KeyProtectionKind? protection,
  String? newPassphraseFile,
}) => _run('keys protect', context, () async {
  if (keysDir == null || keysDir.isEmpty) {
    context.err.writeln('keys protect: --keys <dir> is required.');
    return 64;
  }
  final dir = p.absolute(keysDir);
  final paths = [for (final (_, name) in _keyFiles) p.join(dir, name)];
  for (final path in paths) {
    switch (FileSystemEntity.typeSync(path, followLinks: false)) {
      case FileSystemEntityType.file:
        break;
      case FileSystemEntityType.notFound:
        throw SignerException(66, '$path does not exist.');
      default:
        // Replacing a link would leave the unencrypted key where it points.
        throw SignerException(
          65,
          '$path is not a regular file. Run this on the directory that holds '
          'the real files.',
        );
    }
  }
  // Two runs at once would encrypt with two secrets. The system drops this
  // lock when a run ends in any way, so the file can stay.
  final lock = File(p.join(dir, kKeyLockFile)).openSync(mode: FileMode.append);
  try {
    try {
      lock.lockSync();
    } on FileSystemException {
      throw SignerException(
        65,
        'could not lock $dir: another `hqplugin keys protect` is working on '
        'it, or its disk does not support locks.',
      );
    }
    return await _protect(
      context,
      dir,
      paths,
      protection ??
          (newPassphraseFile == null ? null : KeyProtectionKind.passphrase),
      newPassphraseFile,
    );
  } finally {
    lock.closeSync();
  }
});

Future<int> _protect(
  KeysContext context,
  String dir,
  List<String> paths,
  KeyProtectionKind? protection,
  String? newPassphraseFile,
) async {
  final plain = [
    for (final path in paths)
      if (!isEncryptedKeyFile(path)) path,
  ];
  if (plain.length < paths.length && protection != null) {
    final now = KeyProtection.read(dir)?.kind ?? KeyProtectionKind.passphrase;
    if (now != protection) {
      throw SignerException(
        65,
        'the keys in $dir are already encrypted and open with a ${now.name}. '
        'To change that, copy them to a new directory with `hqplugin keys '
        'export --protection ${protection.name}`.',
      );
    }
  }
  if (plain.isEmpty) {
    context.out.writeln('keys: the keys in $dir are already encrypted.');
    return 0;
  }

  final tool = context.tool;
  await tool.preflight();
  for (final (alg, name) in _keyFiles) {
    final path = p.join(dir, name);
    if (plain.contains(path)) await tool.rawPublicKey(alg, path);
  }

  // One key already encrypted: an earlier run stopped half way, or the author
  // encrypted it with openssl. The other gets the same secret.
  final KeyProtection chosen;
  final String secret;
  if (plain.length < paths.length) {
    chosen = KeyProtection.read(dir) ?? const KeyProtection.passphrase();
    secret = await context.secrets.unlock(dir);
  } else {
    final made = await context.secrets.create(
      protection,
      newPassphraseFile: newPassphraseFile,
      notes: context.err,
    );
    try {
      // Replaces one left by a run that stopped before it encrypted anything.
      made.protection.write(dir);
    } catch (_) {
      await made.undo();
      rethrow;
    }
    secret = made.secret;
    chosen = made.protection;
  }
  tool.keyPassphrase = secret;
  // The secret must open what is already encrypted before more is added.
  for (final (alg, name) in _keyFiles) {
    final path = p.join(dir, name);
    if (!plain.contains(path)) await tool.rawPublicKey(alg, path);
  }

  for (final (alg, name) in _keyFiles) {
    final path = p.join(dir, name);
    if (!plain.contains(path)) continue;
    final work = Directory(dir).createTempSync('.protect-');
    try {
      final copy = p.join(work.path, name);
      await tool.encryptKey(path, copy, passphrase: secret);
      await _restrict(context, copy);
      if (!_same(
        await tool.rawPublicKey(alg, copy),
        await tool.rawPublicKey(alg, path),
      )) {
        throw SignerException(
          70,
          'the encrypted copy of $path is a different key; it was not '
          'replaced.',
        );
      }
      flushToDisk(copy);
      File(copy).renameSync(path);
    } finally {
      work.deleteSync(recursive: true);
    }
  }
  await OpenSslHybridSigner.open(tool, dir);

  context.out
    ..writeln('keys: the private keys in $dir are now encrypted.')
    ..writeln('  ${_opensWith(context, chosen)}')
    ..writeln('  They are the same keys, so your enrollment still holds.')
    ..writeln(_backupAdvice(chosen, dir))
    ..writeln(
      '  - Unencrypted copies may remain in backups, snapshots or synced '
      'folders. Delete them, or if someone else could have read one, ask the '
      'registry to revoke your enrollment and enroll new keys.',
    );
  return 0;
}

/// Warns on [err] when a private key in [keyDir] is not encrypted.
void warnIfUnprotected(String keyDir, StringSink err, String command) {
  final plain = [
    for (final (_, name) in _keyFiles)
      if (File(p.join(keyDir, name)).existsSync() &&
          !isEncryptedKeyFile(p.join(keyDir, name)))
        name,
  ];
  if (plain.isEmpty) return;
  err.writeln(
    '$command: warning: ${plain.join(' and ')} in $keyDir '
    '${plain.length == 1 ? 'is' : 'are'} not encrypted. Run '
    '`hqplugin keys protect --keys $keyDir`.',
  );
}

Future<int> _run(
  String command,
  KeysContext context,
  Future<int> Function() body,
) async {
  try {
    return await body();
  } on SignerException catch (ex) {
    context.err.writeln('$command: ${ex.message}');
    return ex.code;
  } on FileSystemException catch (ex) {
    context.err.writeln(
      '$command: ${ex.message}: ${ex.path} '
      '(${ex.osError?.message ?? 'unknown error'})',
    );
    return 70;
  }
}

/// [restrictToUser], except that a disk without access lists (a FAT USB stick)
/// is only worth a warning: every private key written here is encrypted.
Future<void> _restrict(
  KeysContext context,
  String path, {
  bool directory = false,
}) async {
  try {
    await restrictToUser(path, directory: directory);
  } on SignerException catch (ex) {
    context.err.writeln('keys: warning: ${ex.message}');
  }
}

typedef _KeyWriter =
    Future<void> Function(HybridAlgorithm alg, String path, String secret);

/// Creates a key directory at [dir], [writeKey] writing each private key
/// there. Removes what it made, the keychain entry included, when it fails.
Future<({KeyProtection protection, String publicKeysJson})> _createKeyDir(
  KeysContext context,
  String dir,
  KeyProtectionKind? kind,
  String? newPassphraseFile,
  _KeyWriter writeKey, {
  Map<HybridAlgorithm, List<int>>? expected,
}) async {
  final type = FileSystemEntity.typeSync(dir);
  if (type != FileSystemEntityType.notFound &&
      type != FileSystemEntityType.directory) {
    throw SignerException(65, '$dir exists and is not a directory.');
  }
  final existing = [
    for (final name in [
      kEd25519KeyFile,
      kMlDsa65KeyFile,
      kPublicKeysFile,
      kKeyProtectionFile,
    ])
      if (FileSystemEntity.typeSync(p.join(dir, name), followLinks: false) !=
          FileSystemEntityType.notFound)
        p.join(dir, name),
  ];
  if (existing.isNotEmpty) {
    throw SignerException(
      65,
      'refusing to overwrite existing key material:\n'
      '${existing.map((f) => '  $f').join('\n')}\n'
      '  Choose another --out directory. (Overwriting a private key would '
      'lose the identity it enrolled.)',
    );
  }

  final made = await context.secrets.create(
    kind,
    newPassphraseFile: newPassphraseFile,
    notes: context.err,
  );
  final tool = context.tool;
  final created = !Directory(dir).existsSync();
  final written = <String>[];
  try {
    Directory(dir).createSync(recursive: true);
    // Only a directory made here is locked down; an existing one is the
    // user's own.
    if (created) await _restrict(context, dir, directory: true);
    // Creating this file claims the directory: a second run fails here, and
    // must not remove what the first one made.
    final claim = File(p.join(dir, kKeyProtectionFile));
    try {
      claim.createSync(exclusive: true);
    } on PathExistsException {
      throw SignerException(65, 'another hqplugin is writing keys to $dir.');
    }
    written.add(claim.path);
    made.protection.write(dir);
    tool.keyPassphrase = made.secret;
    final publicKeys = <String, String>{};
    for (final (alg, name) in _keyFiles) {
      final path = p.join(dir, name);
      written.add(path);
      await writeKey(alg, path, made.secret);
      await _restrict(context, path);
      flushToDisk(path);
      final public = await tool.rawPublicKey(alg, path);
      if (expected != null && !_same(public, expected[alg]!)) {
        throw SignerException(70, '$path came out as a different key.');
      }
      publicKeys[alg.sigAlg] = base64.encode(public);
    }
    final json = '${const JsonEncoder.withIndent('  ').convert(publicKeys)}\n';
    written.add(p.join(dir, kPublicKeysFile));
    File(p.join(dir, kPublicKeysFile)).writeAsStringSync(json);
    return (protection: made.protection, publicKeysJson: json);
  } catch (_) {
    // A half-made pair is useless; remove only what this run created.
    for (final f in written) {
      try {
        File(f).deleteSync();
      } catch (_) {}
    }
    if (created) {
      try {
        Directory(dir).deleteSync();
      } catch (_) {}
    }
    await made.undo();
    rethrow;
  }
}

String _opensWith(KeysContext context, KeyProtection protection) =>
    switch (protection.kind) {
      KeyProtectionKind.keychain =>
        'They open with a secret in ${context.secrets.store.name}, entry '
            '${protection.id}.',
      KeyProtectionKind.passphrase => 'They open with your passphrase.',
    };

String _backupAdvice(
  KeyProtection protection,
  String dir,
) => switch (protection.kind) {
  KeyProtectionKind.keychain =>
    '  - Make a backup now: `hqplugin keys export --keys $dir --out <dir>`, '
        'and keep it offline. Without this computer\'s keychain the files '
        'here cannot be opened, and losing the keys means enrolling new '
        'ones.',
  KeyProtectionKind.passphrase =>
    '  - Back the directory up offline now. Without the files and the '
        'passphrase the keys cannot be recovered, and losing them means '
        'enrolling new ones.',
};

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Future<ProcessResult> _runCommand(String executable, List<String> arguments) =>
    Process.run(executable, arguments);
