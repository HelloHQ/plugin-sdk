// The Secret Service (GNOME Keyring, KWallet, KeePassXC) through libsecret's
// `secret-tool`. The secret travels on stdin and stdout, never as an argument.
import 'dart:async';
import 'dart:io';

import 'package:hqplugin/src/author_signing.dart' show runWithStdin;
import 'package:hqplugin/src/secrets/secret_store.dart';

typedef SecretToolRunner =
    Future<ProcessResult> Function(
      String executable,
      List<String> arguments,
      String stdin,
    );

class LinuxSecretService implements SecretStore {
  LinuxSecretService({this.run = _runSecretTool});

  final SecretToolRunner run;

  @override
  String get name => 'the system keyring (Secret Service)';

  List<String> _attributes(String id) => [
    'service',
    kSecretService,
    'account',
    id,
  ];

  @override
  Future<void> write(String id, String secret) async {
    final r = await _tool([
      'store',
      '--label=$kSecretLabel',
      ..._attributes(id),
    ], secret);
    if (r.exitCode != 0) throw _failure('save to', r);
  }

  @override
  Future<String?> read(String id) async {
    final r = await _tool(['lookup', ..._attributes(id)], '');
    if (r.exitCode == 0) return '${r.stdout}';
    // No such entry is exit 1 and silence; anything else says why.
    if ('${r.stderr}'.trim().isEmpty) return null;
    throw _failure('read from', r);
  }

  @override
  Future<void> delete(String id) async {
    final r = await _tool(['clear', ..._attributes(id)], '');
    if (r.exitCode != 0 && '${r.stderr}'.trim().isNotEmpty) {
      throw _failure('delete from', r);
    }
  }

  Future<ProcessResult> _tool(List<String> args, String stdin) async {
    try {
      return await run('secret-tool', args, stdin);
    } on ProcessException {
      throw SecretStoreException(
        'could not use $name: secret-tool is not installed (Debian and '
        'Ubuntu: libsecret-tools; Fedora: libsecret)',
      );
    } on TimeoutException {
      throw SecretStoreException('could not use $name: it did not answer');
    }
  }

  SecretStoreException _failure(String what, ProcessResult r) {
    final why = '${r.stderr}'.trim().split('\n').first;
    return SecretStoreException(
      'could not $what $name: ${why.isEmpty ? 'exit ${r.exitCode}' : why}',
    );
  }
}

/// Long enough for a person to answer the keyring's unlock prompt.
Future<ProcessResult> _runSecretTool(
  String executable,
  List<String> arguments,
  String stdin,
) => runWithStdin(
  executable,
  arguments,
  stdin,
  timeout: const Duration(minutes: 2),
);
