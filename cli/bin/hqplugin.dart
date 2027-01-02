// hqplugin — HelloHQ plugin CLI.
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:hqplugin/src/build.dart';
import 'package:hqplugin/src/key_protection.dart';
import 'package:hqplugin/src/keys_cmd.dart';
import 'package:hqplugin/src/keys_enroll.dart';
import 'package:hqplugin/src/publish.dart';
import 'package:hqplugin/src/test_cmd.dart';

Future<void> main(List<String> args) async {
  final runner =
      CommandRunner<int>('hqplugin', 'Build, test, and publish HelloHQ plugins.')
        ..addCommand(_BuildCommand())
        ..addCommand(_TestCommand())
        ..addCommand(_PublishCommand())
        ..addCommand(_KeysCommand());
  try {
    exitCode = await runner.run(args) ?? 0;
  } on UsageException catch (e) {
    stderr.writeln(e);
    exitCode = 64;
  } finally {
    await endPrompts();
  }
}

class _BuildCommand extends Command<int> {
  @override
  final name = 'build';
  @override
  final description = 'Compile a plugin to a .wasm (or package a Python sidecar).';

  _BuildCommand() {
    argParser
      ..addOption('lang', allowed: ['rust', 'go', 'typescript', 'python'])
      ..addOption('entry', help: 'Entry source file.')
      ..addOption('out', defaultsTo: 'plugin.wasm')
      ..addFlag('inference',
          negatable: false,
          help: 'Build the streaming-inference variant (async `run`). For '
              '--lang go this uses the wasi-on-idle Go fork + preview1 adapter '
              '(\$HQ_GO_WASI_ON_IDLE / --go, \$HQ_PLUGIN_WIT / --wit, '
              '\$HQ_WASI_ADAPTER / --adapter).')
      ..addOption('wit',
          help: 'WIT dir defining the inference world (go --inference).')
      ..addOption('adapter',
          help: 'preview1 reactor adapter path (go --inference).')
      ..addOption('go', help: 'Path to a wasi-on-idle Go (go --inference).');
  }

  @override
  Future<int> run() async {
    return runBuild(
      lang: argResults?['lang'] as String?,
      entry: argResults?['entry'] as String?,
      out: argResults?['out'] as String? ?? 'plugin.wasm',
      inference: argResults?['inference'] as bool? ?? false,
      wit: argResults?['wit'] as String?,
      adapter: argResults?['adapter'] as String?,
      goBin: argResults?['go'] as String?,
    );
  }
}

class _TestCommand extends Command<int> {
  @override
  final name = 'test';
  @override
  final description = 'Run a plugin against the mock host with fixture data.';

  _TestCommand() {
    argParser
      ..addOption('wasm', help: 'Tier-2 plugin .wasm to run.')
      ..addOption('sidecar',
          help: 'Tier-1 Python plugin file or directory to run.')
      ..addMultiOption('grant',
          help: 'Permission id to grant (repeatable). A propose permission '
              'needs its kinds: propose:holdings=crypto_ticker,home.')
      ..addOption('fixture', help: 'JSON fixture of portfolios/currencies.')
      ..addOption('input',
          help: 'Run input JSON.', defaultsTo: '{"function":"main","args":{}}')
      ..addMultiOption('ai-response',
          help: 'Canned AI reply string (repeatable, cycles on exhaustion).')
      ..addOption('bundle', help: 'WebView ui.zip to load (not yet supported).');
  }

  @override
  Future<int> run() async {
    final sidecar = argResults?['sidecar'] as String?;
    if (sidecar != null) {
      // The host calls the sidecar's `run` with {"context": …, "input": …};
      // an explicit --input becomes that `input` (the default sends none).
      Object? input;
      if (argResults!.wasParsed('input')) {
        try {
          input = jsonDecode(argResults!['input'] as String);
        } on FormatException catch (ex) {
          stderr.writeln('test: bad --input: ${ex.message}');
          return 65;
        }
      }
      return runSidecarTest(
        sidecarPath: sidecar,
        grants: (argResults?['grant'] as List<String>?) ?? const [],
        fixturePath: argResults?['fixture'] as String?,
        aiResponses: (argResults?['ai-response'] as List<String>?) ?? const [],
        args: input == null ? const {} : {'context': {}, 'input': input},
      );
    }
    if (argResults?['bundle'] != null) {
      stderr.writeln('test: --bundle (WebView) is not yet supported.');
      return 2;
    }
    return runTest(
      wasmPath: argResults?['wasm'] as String?,
      grants: (argResults?['grant'] as List<String>?) ?? const [],
      fixturePath: argResults?['fixture'] as String?,
      input: argResults?['input'] as String? ?? '{"function":"main","args":{}}',
    );
  }
}

class _PublishCommand extends Command<int> {
  @override
  final name = 'publish';
  @override
  final description =
      'Pin a released plugin in the HelloHQ registry and open its PR.';

  @override
  String get invocation => 'hqplugin publish [--release] [--submit] [options]';

  _PublishCommand() {
    argParser
      ..addOption(
        'version',
        help: 'Version to publish (X.Y.Z). Default: manifest.json\'s version.',
      )
      ..addOption(
        'bump',
        allowed: ['patch', 'minor', 'major'],
        help: 'Bump manifest.json\'s version. Excludes --version.',
      )
      ..addFlag(
        'release',
        negatable: false,
        help:
            'Create a GitHub Release on the plugin repo from the local '
            'files, then pin what the release serves. Without it, the '
            'files manifest.json\'s wasm_url / ui_bundle_url serve are '
            'pinned.',
      )
      ..addOption(
        'repo',
        help:
            '--release: the plugin repo (owner/name). Default: inferred '
            'from `git remote get-url origin`.',
      )
      ..addOption('tag', help: '--release: release tag. Default: v<version>.')
      ..addOption(
        'wasm',
        help:
            '--release: plugin file to upload. Default: ./plugin.wasm '
            '(./plugin.py for a sidecar).',
      )
      ..addOption(
        'ui-bundle',
        help:
            '--release: UI bundle to upload. Default: ./ui.zip when '
            'ui_type is webview.',
      )
      ..addOption(
        'icon',
        help:
            '--release: sidebar icon SVG to upload. Default: ./icon.svg when '
            'manifest.json has an https sidebar_icon. With no sidebar_icon, '
            'only an explicit --icon adds one.',
      )
      ..addFlag(
        'allow-dirty',
        negatable: false,
        help: '--release: allow uncommitted changes in the plugin repo.',
      )
      ..addFlag(
        'submit',
        negatable: false,
        help:
            'Create the release (with --release) and open or update the '
            'registry PR through `gh`. Without it nothing is changed.',
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help:
            'Only print the plan (overrides --submit). Downloads and '
            'hashes the artifacts; no release, fork, push or PR.',
      )
      ..addFlag(
        'first-party',
        negatable: false,
        help:
            'HelloHQ maintainers only (checked against the HelloHQ org): '
            'allow provenance core and keep manifest.json\'s trust_tier.',
      )
      ..addOption(
        'sign-key',
        valueHelp: 'dir',
        help:
            'Sign as an enrolled author: the directory with ed25519.pem and '
            'ml-dsa-65.pem (`hqplugin keys generate`). Adds '
            'plugins/<id>/author-signatures.json to the PR; needs OpenSSL '
            '3.5+. Default: \$HQPLUGIN_AUTHOR_KEY_DIR. Excludes --first-party.',
      )
      ..addOption(
        'openssl',
        valueHelp: 'path',
        help:
            'OpenSSL 3.5+ binary for --sign-key. Default: '
            '\$HQPLUGIN_OPENSSL, else `openssl` on PATH.',
      );
    _addPassphraseFileOption(argParser);
  }

  @override
  Future<int> run() async {
    final a = argResults!;
    return runPublish(
      version: a['version'] as String?,
      bump: a['bump'] as String?,
      release: a['release'] as bool,
      repo: a['repo'] as String?,
      tag: a['tag'] as String?,
      wasmPath: a['wasm'] as String?,
      uiBundlePath: a['ui-bundle'] as String?,
      iconPath: a['icon'] as String?,
      allowDirty: a['allow-dirty'] as bool,
      submit: a['submit'] as bool,
      dryRun: a['dry-run'] as bool,
      firstParty: a['first-party'] as bool,
      signKeyDir: a['sign-key'] as String?,
      passphraseFile: a['passphrase-file'] as String?,
      opensslPath: a['openssl'] as String?,
    );
  }
}

class _KeysCommand extends Command<int> {
  @override
  final name = 'keys';
  @override
  final description =
      'Create the hybrid key pair an author signs plugins with, and enroll it.';

  _KeysCommand() {
    addSubcommand(_KeysGenerateCommand());
    addSubcommand(_KeysProtectCommand());
    addSubcommand(_KeysExportCommand());
    addSubcommand(_KeysEnrollCommand());
  }
}

void _addOpenSslOption(ArgParser parser) => parser.addOption(
  'openssl',
  valueHelp: 'path',
  help:
      'OpenSSL 3.5+ binary. Default: \$HQPLUGIN_OPENSSL, else `openssl` '
      'on PATH.',
);

void _addPassphraseFileOption(ArgParser parser) => parser.addOption(
  'passphrase-file',
  valueHelp: 'file',
  help:
      'For keys protected by a passphrase: a file whose first line is the '
      'passphrase. Default: \$HQPLUGIN_AUTHOR_KEY_PASSPHRASE_FILE, else you '
      'are asked.',
);

/// `--protection` and `--new-passphrase-file`, for commands that write keys.
void _addProtectionOptions(ArgParser parser, {String? defaultsTo}) => parser
  ..addOption(
    'protection',
    allowed: [for (final k in KeyProtectionKind.values) k.name],
    defaultsTo: defaultsTo,
    help:
        'What opens the encrypted key files: a secret in this computer\'s '
        'keychain, or a passphrase.'
        '${defaultsTo == null ? ' Default: the keychain, or a passphrase when '
                  'there is none.' : ''}',
  )
  ..addOption(
    'new-passphrase-file',
    valueHelp: 'file',
    help:
        'A file whose first line is the new passphrase, instead of being '
        'asked for it.',
  );

KeyProtectionKind? _protection(ArgResults a) => switch (a['protection']) {
  final String name => KeyProtectionKind.values.byName(name),
  _ => null,
};

/// `--new-passphrase-file` contradicts `--protection keychain`.
void _checkProtection(Command<int> command, ArgResults a) {
  if (_protection(a) == KeyProtectionKind.keychain &&
      a['new-passphrase-file'] != null) {
    command.usageException(
      '--new-passphrase-file goes with --protection passphrase.',
    );
  }
}

class _KeysGenerateCommand extends Command<int> {
  @override
  final name = 'generate';
  @override
  final description =
      'Create ed25519.pem and ml-dsa-65.pem, encrypted, and public-keys.json.';

  _KeysGenerateCommand() {
    argParser.addOption(
      'out',
      valueHelp: 'dir',
      help:
          'Directory for the keys. Created if missing; never overwrites an '
          'existing key.',
    );
    _addProtectionOptions(argParser);
    _addOpenSslOption(argParser);
  }

  @override
  Future<int> run() async {
    final a = argResults!;
    _checkProtection(this, a);
    return runKeysGenerate(
      KeysContext(opensslPath: a['openssl'] as String?),
      outDir: a['out'] as String?,
      protection: _protection(a),
      newPassphraseFile: a['new-passphrase-file'] as String?,
    );
  }
}

class _KeysProtectCommand extends Command<int> {
  @override
  final name = 'protect';
  @override
  final description =
      'Encrypt key files made by an older hqplugin, in place.';

  _KeysProtectCommand() {
    argParser.addOption(
      'keys',
      valueHelp: 'dir',
      help: 'The key directory. Default: \$HQPLUGIN_AUTHOR_KEY_DIR.',
    );
    _addProtectionOptions(argParser);
    _addPassphraseFileOption(argParser);
    _addOpenSslOption(argParser);
  }

  @override
  Future<int> run() async {
    final a = argResults!;
    _checkProtection(this, a);
    return runKeysProtect(
      KeysContext(
        opensslPath: a['openssl'] as String?,
        passphraseFile: a['passphrase-file'] as String?,
      ),
      keysDir:
          a['keys'] as String? ??
          Platform.environment['HQPLUGIN_AUTHOR_KEY_DIR'],
      protection: _protection(a),
      newPassphraseFile: a['new-passphrase-file'] as String?,
    );
  }
}

class _KeysExportCommand extends Command<int> {
  @override
  final name = 'export';
  @override
  final description =
      'Copy your keys to a new directory: a backup under a passphrase, or '
      'the restore of one into this computer\'s keychain.';

  _KeysExportCommand() {
    argParser
      ..addOption(
        'keys',
        valueHelp: 'dir',
        help: 'The key directory. Default: \$HQPLUGIN_AUTHOR_KEY_DIR.',
      )
      ..addOption(
        'out',
        valueHelp: 'dir',
        help: 'Where the copy goes. Never overwrites an existing key.',
      );
    _addProtectionOptions(argParser, defaultsTo: 'passphrase');
    _addPassphraseFileOption(argParser);
    _addOpenSslOption(argParser);
  }

  @override
  Future<int> run() async {
    final a = argResults!;
    _checkProtection(this, a);
    return runKeysExport(
      KeysContext(
        opensslPath: a['openssl'] as String?,
        passphraseFile: a['passphrase-file'] as String?,
      ),
      keysDir:
          a['keys'] as String? ??
          Platform.environment['HQPLUGIN_AUTHOR_KEY_DIR'],
      outDir: a['out'] as String?,
      protection: _protection(a)!,
      newPassphraseFile: a['new-passphrase-file'] as String?,
    );
  }
}

class _KeysEnrollCommand extends Command<int> {
  @override
  final name = 'enroll';
  @override
  final description =
      'Write the registry enrollment file (authors/<slug>.json) for your keys.';

  @override
  String get invocation =>
      'hqplugin keys enroll --keys <dir> --slug <slug> --prefix <p> '
      '(--github-user <login> | --oidc-subject <id>) [options]';

  _KeysEnrollCommand() {
    argParser
      ..addOption(
        'keys',
        valueHelp: 'dir',
        help:
            'The directory `keys generate` wrote (ed25519.pem, ml-dsa-65.pem). '
            'Default: \$HQPLUGIN_AUTHOR_KEY_DIR.',
      )
      ..addOption(
        'slug',
        help: 'Your author slug: 3-40 chars of a-z, 0-9, "-". It names the file.',
      )
      ..addMultiOption(
        'prefix',
        valueHelp: 'com.example.',
        help:
            'A plugin id prefix you may sign: dotted, ending in ".", at least '
            'two labels, not com.hellohq. Repeat for up to 8; they are sorted.',
      )
      ..addOption(
        'github-user',
        valueHelp: 'login',
        help:
            'Your GitHub login; the numeric account id is looked up with '
            '`gh api users/<login>`. Excludes --oidc-subject.',
      )
      ..addOption(
        'oidc-subject',
        valueHelp: 'id',
        help:
            'The stable OIDC subject instead of --github-user (for GitHub: '
            'the numeric account id, not the login).',
      )
      ..addOption(
        'oidc-issuer',
        valueHelp: 'https-url',
        help: 'With --oidc-subject: the issuer. Default: https://github.com.',
      )
      ..addOption(
        'out',
        valueHelp: 'file',
        help:
            'Where to write the enrollment. Default: ./<slug>.json. Never '
            'overwrites an existing file.',
      )
      ..addOption(
        'registry-dir',
        valueHelp: 'dir',
        help:
            'A plugin-registry checkout: run its own scripts/check-authors.mjs '
            'on a scratch copy, which also catches a reused key or an '
            'overlapping prefix. Needs node.',
      )
      ..addOption(
        'openssl',
        valueHelp: 'path',
        help:
            'OpenSSL 3.5+ binary. Default: \$HQPLUGIN_OPENSSL, else `openssl` '
            'on PATH.',
      );
    _addPassphraseFileOption(argParser);
  }

  @override
  Future<int> run() async {
    final a = argResults!;
    return runKeysEnroll(
      keysDir: a['keys'] as String?,
      slug: a['slug'] as String?,
      prefixes: a['prefix'] as List<String>,
      githubUser: a['github-user'] as String?,
      oidcSubject: a['oidc-subject'] as String?,
      oidcIssuer: a['oidc-issuer'] as String?,
      outPath: a['out'] as String?,
      registryDir: a['registry-dir'] as String?,
      passphraseFile: a['passphrase-file'] as String?,
      opensslPath: a['openssl'] as String?,
    );
  }
}
