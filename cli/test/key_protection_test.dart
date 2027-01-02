// Author keys at rest: how they are encrypted, opened, migrated and copied.
import 'dart:convert';
import 'dart:io';

import 'package:hqplugin/src/author_signing.dart';
import 'package:hqplugin/src/key_protection.dart';
import 'package:hqplugin/src/keys_cmd.dart';
import 'package:hqplugin/src/private_files.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/author_test_support.dart';

const _pass = 'correct horse battery';
const _pems = [kEd25519KeyFile, kMlDsa65KeyFile];

void main() {
  late FakeOpenSsl fake;
  late MemorySecretStore store;
  late StringBuffer out;
  late StringBuffer err;
  late Directory work;
  setUp(() {
    fake = FakeOpenSsl();
    store = MemorySecretStore();
    out = StringBuffer();
    err = StringBuffer();
    work = tempDir('hqplugin_protect_');
  });

  String file(String name, String text) =>
      (File(p.join(work.path, name))..writeAsStringSync(text)).path;

  KeysContext context({
    List<String> typed = const [],
    String? passphraseFile,
  }) => KeysContext(
    runner: fake.call,
    stdinRunner: fake.callWithStdin,
    environment: const {},
    secrets: testSecrets(
      store: store,
      typed: typed,
      passphraseFile: passphraseFile,
    ),
    out_: out,
    err_: err,
  );

  Future<Map<HybridAlgorithm, List<int>>> publicKeys(
    String dir, {
    List<String> typed = const [],
  }) async {
    final signer = await OpenSslHybridSigner.open(
      OpenSslTool(run: fake.call, runStdin: fake.callWithStdin),
      dir,
      unlock: testSecrets(store: store, typed: typed).unlock,
    );
    return signer.publicKeys;
  }

  bool encrypted(String dir) =>
      _pems.every((f) => isEncryptedKeyFile(p.join(dir, f)));

  /// No secret may be printed or passed as a command argument.
  void expectNotShown(Iterable<String> secrets) {
    final shown = '$out$err${fake.calls}';
    for (final s in secrets) {
      expect(shown, isNot(contains(s)));
    }
  }

  group('keys generate', () {
    test('uses the keychain by default', () async {
      final dir = p.join(work.path, 'k');
      expect(await runKeysGenerate(context(), outDir: dir), 0, reason: '$err');
      expect(encrypted(dir), isTrue);
      final entry = store.entries.entries.single;
      expect(
        jsonDecode(File(p.join(dir, kKeyProtectionFile)).readAsStringSync()),
        {'version': 1, 'protection': 'keychain', 'keychain_entry': entry.key},
      );
      expect(base64Url.decode('${entry.value}='), hasLength(32));
      expectNotShown([entry.value]);
      expect('$out', contains(entry.key));
      expect(await publicKeys(dir), hasLength(2));
    });

    test('no private key is ever written unencrypted', () async {
      final dir = p.join(work.path, 'k');
      await runKeysGenerate(context(), outDir: dir);
      final plain = [
        for (final c in fake.calls)
          if (c.first == 'genpkey' && !c.contains('-aes-256-cbc')) c,
      ];
      // Only the throwaway key that checks openssl can do ML-DSA-65.
      expect(plain, hasLength(1));
      expect(plain.single.last, endsWith('probe.pem'));
    });

    test('without a keychain it says why and asks for a passphrase', () async {
      store.broken = 'no keychain here';
      final dir = p.join(work.path, 'k');
      expect(
        await runKeysGenerate(context(typed: [_pass, _pass]), outDir: dir),
        0,
        reason: '$err',
      );
      expect('$err', contains('no keychain here. Using a passphrase instead'));
      expect(
        jsonDecode(File(p.join(dir, kKeyProtectionFile)).readAsStringSync()),
        {'version': 1, 'protection': 'passphrase'},
      );
      expectNotShown([_pass]);
      expect(await publicKeys(dir, typed: [_pass]), hasLength(2));
    });

    test('with neither keychain nor terminal it writes nothing', () async {
      store.broken = 'no keychain here';
      final dir = p.join(work.path, 'k');
      expect(await runKeysGenerate(context(), outDir: dir), 69);
      expect('$err', contains('Unencrypted keys are not written'));
      expect(Directory(dir).existsSync(), isFalse);
    });

    test('--protection keychain does not fall back', () async {
      store.broken = 'no keychain here';
      expect(
        await runKeysGenerate(
          context(typed: [_pass, _pass]),
          outDir: p.join(work.path, 'k'),
          protection: KeyProtectionKind.keychain,
        ),
        69,
      );
    });

    test('refuses a weak, mistyped or unportable passphrase', () async {
      for (final (typed, why) in [
        (['short', 'short'], 'shorter than'),
        ([_pass, '$_pass!'], 'differ'),
        (['pässphrase long enough', 'pässphrase long enough'], 'ASCII'),
        ([' ' * 12, ' ' * 12], 'shorter than'),
        (['x' * 513, 'x' * 513], 'longer than'),
      ]) {
        err.clear();
        final dir = p.join(work.path, 'k');
        expect(
          await runKeysGenerate(
            context(typed: typed),
            outDir: dir,
            protection: KeyProtectionKind.passphrase,
          ),
          65,
        );
        expect('$err', contains(why));
        expect(Directory(dir).existsSync(), isFalse);
      }
    });

    test('takes the first line of --new-passphrase-file', () async {
      final dir = p.join(work.path, 'k');
      expect(
        await runKeysGenerate(
          context(),
          outDir: dir,
          newPassphraseFile: file('pass', '$_pass\r\nsecond line\n'),
        ),
        0,
        reason: '$err',
      );
      expect(store.entries, isEmpty);
      expect(await publicKeys(dir, typed: [_pass]), hasLength(2));
    });
  });

  test('a run that loses a race leaves the winner alone', () async {
    final dir = p.join(work.path, 'k');
    // The winner finishes while the loser waits at its prompt.
    final loser = KeysContext(
      runner: fake.call,
      stdinRunner: fake.callWithStdin,
      environment: const {},
      secrets: KeySecrets(
        environment: const {},
        store: store,
        prompt: (_) async {
          if (!Directory(dir).existsSync()) {
            expect(await runKeysGenerate(context(), outDir: dir), 0);
          }
          return _pass;
        },
      ),
      out_: out,
      err_: err,
    );
    expect(
      await runKeysGenerate(
        loser,
        outDir: dir,
        protection: KeyProtectionKind.passphrase,
      ),
      65,
    );
    expect('$err', contains('another hqplugin is writing'));
    expect(await publicKeys(dir), hasLength(2));
  });

  test('only the PEM header decides whether a file is encrypted', () {
    expect(
      isEncryptedKeyFile(
        file(
          'late.pem',
          '${'note\n' * 2000}-----BEGIN ENCRYPTED PRIVATE KEY-----\r\nx\n',
        ),
      ),
      isTrue,
    );
    expect(isEncryptedKeyFile(file('no.pem', 'not a key')), isFalse);
    expect(
      () => isEncryptedKeyFile(p.join(work.path, 'absent')),
      throwsA(isA<SignerException>().having((e) => e.code, 'code', 66)),
    );
  });

  group('opening keys', () {
    test('a keychain entry that is gone is exit 66', () async {
      final dir = p.join(work.path, 'k');
      await runKeysGenerate(context(), outDir: dir);
      store.entries.clear();
      await expectLater(
        publicKeys(dir),
        throwsA(
          isA<SignerException>()
              .having((e) => e.code, 'code', 66)
              .having((e) => e.message, 'message', contains('keys export')),
        ),
      );
    });

    test('no passphrase to be had is exit 66', () async {
      final dir = p.join(work.path, 'k');
      await runKeysGenerate(
        context(),
        outDir: dir,
        newPassphraseFile: file('pass', _pass),
      );
      await expectLater(
        publicKeys(dir),
        throwsA(isA<SignerException>().having((e) => e.code, 'code', 66)),
      );
    });

    test('a protection file it does not understand is exit 65', () {
      for (final text in [
        'nonsense',
        '{"version":2,"protection":"passphrase"}',
        '{"version":1,"protection":"none"}',
        '{"version":1,"protection":"keychain","keychain_entry":"../x"}',
        '{"version":1,"protection":"keychain"}',
      ]) {
        File(p.join(work.path, kKeyProtectionFile)).writeAsStringSync(text);
        expect(
          () => KeyProtection.read(work.path),
          throwsA(isA<SignerException>().having((e) => e.code, 'code', 65)),
          reason: text,
        );
      }
    });

    test(
      'unencrypted keys still open, with a warning to protect them',
      () async {
        final dir = FakeOpenSsl.keyDir().path;
        expect(await publicKeys(dir), hasLength(2));
        warnIfUnprotected(dir, err, 'publish');
        expect('$err', contains('hqplugin keys protect --keys $dir'));
      },
    );
  });

  group('keys protect', () {
    test('encrypts in place and keeps the same keys', () async {
      final dir = FakeOpenSsl.keyDir().path;
      final before = await publicKeys(dir);
      expect(await runKeysProtect(context(), keysDir: dir), 0, reason: '$err');
      expect(encrypted(dir), isTrue);
      expect(await publicKeys(dir), before);
      expect(store.entries, hasLength(1));
      expect(Directory(dir).listSync().map((e) => p.basename(e.path)).toSet(), {
        ..._pems,
        kKeyProtectionFile,
        kKeyLockFile,
      });
      expectNotShown([store.entries.values.single, kFakeSecretMarker]);
      if (!Platform.isWindows) {
        for (final f in _pems) {
          expect(File(p.join(dir, f)).statSync().mode & 0x1ff, 0x180);
        }
      }
      out.clear();
      expect(await runKeysProtect(context(), keysDir: dir), 0);
      expect('$out', contains('already encrypted'));
    });

    test('a run that failed leaves working keys and can be repeated', () async {
      final dir = FakeOpenSsl.keyDir().path;
      final before = await publicKeys(dir);
      fake.encryptExit = 1;
      expect(await runKeysProtect(context(), keysDir: dir), 65);
      expect(await publicKeys(dir), before);
      fake.encryptExit = 0;
      expect(await runKeysProtect(context(), keysDir: dir), 0, reason: '$err');
      expect(encrypted(dir), isTrue);
      expect(await publicKeys(dir), before);
    });

    test('a damaged protection file does not stop a first run', () async {
      final dir = FakeOpenSsl.keyDir().path;
      File(p.join(dir, kKeyProtectionFile)).createSync();
      expect(await runKeysProtect(context(), keysDir: dir), 0, reason: '$err');
      expect(await publicKeys(dir), hasLength(2));
    });

    test('a second run at the same time is refused', () async {
      final dir = FakeOpenSsl.keyDir().path;
      // The lock is between processes, so the second run must be one.
      final lock = File(
        p.join(dir, kKeyLockFile),
      ).openSync(mode: FileMode.append)..lockSync();
      addTearDown(lock.closeSync);
      final r = await Process.run(Platform.resolvedExecutable, [
        'run',
        'bin/hqplugin.dart',
        'keys',
        'protect',
        '--keys',
        dir,
        '--new-passphrase-file',
        file('pass', _pass),
      ]);
      expect(r.exitCode, 65, reason: '${r.stderr}');
      expect('${r.stderr}', contains('is working on '));
      expect(encrypted(dir), isFalse);
    });

    test('asking for another protection is an error, not ignored', () async {
      final dir = FakeOpenSsl.keyDir().path;
      await runKeysProtect(context(), keysDir: dir);
      expect(
        await runKeysProtect(
          context(),
          keysDir: dir,
          protection: KeyProtectionKind.passphrase,
        ),
        65,
      );
      expect('$err', contains('keys export --protection passphrase'));
    });

    test('finishes a half-encrypted directory with the same secret', () async {
      final dir = FakeOpenSsl.keyDir().path;
      final before = await publicKeys(dir);
      final plain = File(p.join(dir, kMlDsa65KeyFile)).readAsStringSync();
      await runKeysProtect(context(), keysDir: dir);
      File(p.join(dir, kMlDsa65KeyFile)).writeAsStringSync(plain);
      expect(await runKeysProtect(context(), keysDir: dir), 0, reason: '$err');
      expect(store.entries, hasLength(1));
      expect(encrypted(dir), isTrue);
      expect(await publicKeys(dir), before);
    });

    test('a wrong passphrase for the encrypted half changes nothing', () async {
      final dir = FakeOpenSsl.keyDir().path;
      final plain = File(p.join(dir, kMlDsa65KeyFile)).readAsStringSync();
      await runKeysProtect(
        context(),
        keysDir: dir,
        newPassphraseFile: file('pass', _pass),
      );
      File(p.join(dir, kMlDsa65KeyFile)).writeAsStringSync(plain);
      expect(
        await runKeysProtect(context(typed: ['something else']), keysDir: dir),
        65,
      );
      expect(File(p.join(dir, kMlDsa65KeyFile)).readAsStringSync(), plain);
    });

    test(
      'refuses a linked key file (exit 65) and a missing one (66)',
      () async {
        final real = FakeOpenSsl.keyDir().path;
        final dir = Directory(p.join(work.path, 'linked'))..createSync();
        expect(await runKeysProtect(context(), keysDir: dir.path), 66);
        for (final f in _pems) {
          Link(p.join(dir.path, f)).createSync(p.join(real, f));
        }
        expect(await runKeysProtect(context(), keysDir: dir.path), 65);
        expect(encrypted(real), isFalse);
      },
      testOn: '!windows',
    );
  });

  group('keys export', () {
    test('makes a passphrase backup, which restores to a keychain', () async {
      final dir = p.join(work.path, 'k');
      await runKeysGenerate(context(), outDir: dir);
      final keys = await publicKeys(dir);
      final backup = p.join(work.path, 'backup');
      expect(
        await runKeysExport(
          context(typed: [_pass, _pass]),
          keysDir: dir,
          outDir: backup,
        ),
        0,
        reason: '$err',
      );
      // Another computer: nothing in its keychain.
      store.entries.clear();
      expect(await publicKeys(backup, typed: [_pass]), keys);
      final restored = p.join(work.path, 'restored');
      expect(
        await runKeysExport(
          context(typed: [_pass]),
          keysDir: backup,
          outDir: restored,
          protection: KeyProtectionKind.keychain,
        ),
        0,
        reason: '$err',
      );
      expect(await publicKeys(restored), keys);
      expectNotShown([_pass, store.entries.values.single]);
    });

    test('never overwrites, and a wrong passphrase writes nothing', () async {
      final dir = p.join(work.path, 'k');
      final pass = file('pass', _pass);
      await runKeysGenerate(context(), outDir: dir, newPassphraseFile: pass);
      expect(
        await runKeysExport(
          context(passphraseFile: pass),
          keysDir: dir,
          outDir: dir,
          newPassphraseFile: pass,
        ),
        65,
      );
      final backup = p.join(work.path, 'backup');
      expect(
        await runKeysExport(
          context(typed: ['wrong passphrase', _pass, _pass]),
          keysDir: dir,
          outDir: backup,
        ),
        65,
      );
      expect(Directory(backup).existsSync(), isFalse);
    });
  });

  group('real openssl', () {
    final caps = detectOpenSsl();

    test('0.1 keys are protected, sign and restore; scrypt is used', () async {
      final dir = p.join(work.path, 'old');
      Directory(dir).createSync();
      final tool = OpenSslTool(run: Process.run, executable: caps.executable);
      await tool.generateKey(
        HybridAlgorithm.ed25519,
        p.join(dir, kEd25519KeyFile),
      );
      await tool.generateKey(
        HybridAlgorithm.mlDsa65,
        p.join(dir, kMlDsa65KeyFile),
      );
      final before = (await OpenSslHybridSigner.open(tool, dir)).publicKeys;
      final pass = file('pass', _pass);
      KeysContext real({
        String? passphraseFile,
        List<String> typed = const [],
      }) => KeysContext(
        opensslPath: caps.executable,
        environment: const {},
        secrets: testSecrets(
          store: store,
          typed: typed,
          passphraseFile: passphraseFile,
        ),
        out_: out,
        err_: err,
      );
      expect(await runKeysProtect(real(), keysDir: dir), 0, reason: '$err');
      final backup = p.join(work.path, 'backup');
      expect(
        await runKeysExport(
          real(),
          keysDir: dir,
          outDir: backup,
          newPassphraseFile: pass,
        ),
        0,
        reason: '$err',
      );
      for (final (d, secrets) in [
        (dir, testSecrets(store: store)),
        (backup, testSecrets(passphraseFile: pass)),
      ]) {
        final opened = await OpenSslHybridSigner.open(
          OpenSslTool(run: Process.run, executable: caps.executable),
          d,
          unlock: secrets.unlock,
        );
        expect(opened.publicKeys, before);
        final sigs = await opened.sign([1, 2, 3]);
        expect(await opened.verify([1, 2, 3], sigs), isTrue);
        final asn1 = await Process.run(caps.executable, [
          'asn1parse',
          '-in',
          p.join(d, kMlDsa65KeyFile),
        ]);
        expect(
          '${asn1.stdout}',
          allOf(contains('scrypt'), contains('aes-256')),
        );
      }
      err.clear();
      expect(
        await runKeysExport(
          real(typed: ['not the passphrase']),
          keysDir: backup,
          outDir: p.join(work.path, 'never'),
        ),
        65,
      );
      expect('$err', contains('wrong passphrase'));
    }, skip: skipUnlessPq(caps));
  });

  group('limiting files to the user', () {
    test('reads the SID from whoami', () {
      expect(
        windowsUserSid('"host\\some user","S-1-5-21-1-2-3-1001"\r\n'),
        'S-1-5-21-1-2-3-1001',
      );
      expect(windowsUserSid('host\\user'), isNull);
    });

    test('icacls drops inherited access and grants only the SID', () {
      expect(icaclsArguments(r'C:\k\a.pem', 'S-1-5-9', directory: false), [
        r'C:\k\a.pem',
        '/inheritance:r',
        '/grant:r',
        '*S-1-5-9:F',
      ]);
      expect(
        icaclsArguments(r'C:\k', 'S-1-5-9', directory: true).last,
        '*S-1-5-9:(OI)(CI)F',
      );
      expect(
        windowsSystemDirectory({'SystemRoot': r'D:\Win'}),
        r'D:\Win\System32',
      );
    });

    test('a real file is listed for this Windows user alone', () async {
      final path = file('a.pem', 'x');
      final icacls = p.windows.join(
        windowsSystemDirectory(Platform.environment),
        'icacls.exe',
      );
      // An entry set on the file itself, for Everyone.
      await Process.run(icacls, [path, '/grant', '*S-1-1-0:R']);
      await restrictToUser(path);
      final acl = '${(await Process.run(icacls, [path])).stdout}';
      expect(':('.allMatches(acl), hasLength(1), reason: acl);
      expect(File(path).readAsStringSync(), 'x');
    }, testOn: 'windows');
  });
}
