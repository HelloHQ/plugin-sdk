// Limits files and directories to the current user.
import 'dart:io';

import 'package:hqplugin/src/author_signing.dart' show SignerException;
import 'package:path/path.dart' as p;

/// Makes [path] readable and writable by the current user only: mode 600, or
/// 700 for a directory; on Windows, an access list naming only this user.
Future<void> restrictToUser(String path, {bool directory = false}) async {
  final ProcessResult r;
  if (Platform.isWindows) {
    final system = windowsSystemDirectory(Platform.environment);
    final who = await Process.run(p.windows.join(system, 'whoami.exe'), const [
      '/user',
      '/fo',
      'csv',
      '/nh',
    ]);
    final sid = windowsUserSid('${who.stdout}');
    if (who.exitCode != 0 || sid == null) {
      throw SignerException(70, 'could not tell which Windows user this is.');
    }
    final icacls = p.windows.join(system, 'icacls.exe');
    // First back to inherited access only: the grant below leaves entries that
    // were set on the file itself.
    final reset = await Process.run(icacls, [path, '/reset']);
    r = reset.exitCode != 0
        ? reset
        : await Process.run(
            icacls,
            icaclsArguments(path, sid, directory: directory),
          );
  } else {
    r = await Process.run('chmod', [directory ? '700' : '600', path]);
  }
  if (r.exitCode != 0) {
    throw SignerException(
      70,
      'could not restrict $path to your user: ${'${r.stderr}${r.stdout}'.trim()}',
    );
  }
}

/// Makes sure the contents of [path] are on the disk, not only in a cache.
void flushToDisk(String path) {
  final file = File(path).openSync(mode: FileMode.append);
  try {
    file.flushSync();
  } finally {
    file.closeSync();
  }
}

/// Full paths are used because Git Bash puts a different `whoami` on PATH.
String windowsSystemDirectory(Map<String, String> environment) =>
    p.windows.join(environment['SystemRoot'] ?? r'C:\Windows', 'System32');

/// The SID in `whoami /user /fo csv /nh` output (`"host\user","S-1-5-..."`).
String? windowsUserSid(String csv) =>
    RegExp(r'"(S-1-[0-9-]+)"\s*$').firstMatch(csv.trim())?.group(1);

/// Drops inherited access and grants full control to [sid] alone. A SID rather
/// than a name: names can be ambiguous or localized.
List<String> icaclsArguments(
  String path,
  String sid, {
  required bool directory,
}) => [
  path,
  '/inheritance:r',
  '/grant:r',
  '*$sid:${directory ? '(OI)(CI)' : ''}F',
];
