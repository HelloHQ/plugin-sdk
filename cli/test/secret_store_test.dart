// The system keychains. Each real one is tested only on its own system and
// never touches the user's: macOS uses a temporary keychain file, Linux needs
// HQPLUGIN_TEST_SECRET_SERVICE=1 (a throwaway session), Windows a deleted entry.
import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:hqplugin/src/author_signing.dart'
    show newKeySecret, runWithStdin;
import 'package:hqplugin/src/secrets/linux_secret_service.dart';
import 'package:hqplugin/src/secrets/macos_keychain.dart';
import 'package:hqplugin/src/secrets/secret_store.dart';
import 'package:hqplugin/src/secrets/windows_credentials.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/author_test_support.dart';

const _id = '00112233445566778899aabbccddeeff';

Future<void> _roundTrip(
  SecretStore store, {
  Future<void> Function()? whileSaved,
}) async {
  addTearDown(() => store.delete(_id));
  final secret = newKeySecret();
  expect(await store.read(_id), isNull);
  await store.write(_id, secret);
  expect(await store.read(_id), secret);
  await whileSaved?.call();
  await store.delete(_id);
  expect(await store.read(_id), isNull);
  await store.delete(_id);
}

void main() {
  test('macOS keychain: save, read, delete', () async {
    final path = p.join(tempDir('hqplugin_keychain_').path, 't.keychain-db');
    Future<void> security(List<String> args) async {
      final r = await Process.run('/usr/bin/security', args);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    }

    // Made by path only: it is never added to the search list.
    await security(['create-keychain', '-p', 'test', path]);
    addTearDown(() => security(['delete-keychain', path]));
    await security(['unlock-keychain', '-p', 'test', path]);
    await _roundTrip(
      MacOsKeychain(keychainPath: path),
      whileSaved: () async {
        final login = await Process.run('/usr/bin/security', [
          'find-generic-password',
          '-s',
          kSecretService,
          '-a',
          _id,
        ]);
        expect(login.exitCode, 44, reason: 'not in the login keychain');
      },
    );
  }, testOn: 'mac-os');

  test('a macOS keychain that does not exist is an error', () async {
    await expectLater(
      MacOsKeychain(keychainPath: '/nonexistent/x.keychain').read(_id),
      throwsA(isA<SecretStoreException>()),
    );
  }, testOn: 'mac-os');

  test('Windows Credential Manager: save, read, delete', () async {
    await _roundTrip(WindowsCredentialStore());
  }, testOn: 'windows');

  test('the Windows credential struct has the 64-bit layout', () {
    expect(sizeOf<CredentialW>(), 80);
  }, skip: sizeOf<IntPtr>() == 8 ? null : 'needs a 64-bit system');

  test(
    'Linux Secret Service: save, read, delete',
    () => _roundTrip(LinuxSecretService()),
    testOn: 'linux',
    skip: Platform.environment['HQPLUGIN_TEST_SECRET_SERVICE'] == '1'
        ? null
        : 'set HQPLUGIN_TEST_SECRET_SERVICE=1 in a throwaway session',
  );

  test('a program that leaves its output open still times out', () async {
    final watch = Stopwatch()..start();
    await expectLater(
      runWithStdin(
        'sh',
        ['-c', 'sleep 5 & exit 0'],
        '',
        timeout: const Duration(milliseconds: 500),
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
  }, testOn: '!windows');

  group('secret-tool', () {
    LinuxSecretService service(
      FutureOr<ProcessResult> Function(List<String> args, String stdin) run,
    ) => LinuxSecretService(run: (exe, args, stdin) async => run(args, stdin));

    test('gets the secret on stdin, never as an argument', () async {
      late List<String> args;
      late String stdin;
      await service((a, s) {
        args = a;
        stdin = s;
        return ProcessResult(1, 0, '', '');
      }).write(_id, 'the-secret');
      expect(stdin, 'the-secret');
      expect(args, [
        'store',
        '--label=$kSecretLabel',
        'service',
        kSecretService,
        'account',
        _id,
      ]);
    });

    test('tells a missing entry from a broken service', () async {
      expect(
        await service((_, _) => ProcessResult(1, 1, '', '')).read(_id),
        isNull,
      );
      await expectLater(
        service((_, _) => ProcessResult(1, 1, '', 'no D-Bus\n')).read(_id),
        throwsA(
          isA<SecretStoreException>().having(
            (e) => e.message,
            'message',
            contains('no D-Bus'),
          ),
        ),
      );
    });

    test('not installed and not answering are named', () async {
      for (final (error, text) in <(Exception, String)>[
        (const ProcessException('secret-tool', []), 'libsecret-tools'),
        (TimeoutException('x'), 'did not answer'),
      ]) {
        await expectLater(
          service((_, _) => throw error).read(_id),
          throwsA(
            isA<SecretStoreException>().having(
              (e) => e.message,
              'message',
              contains(text),
            ),
          ),
        );
      }
    });
  });
}
