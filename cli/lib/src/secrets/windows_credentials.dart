// Windows Credential Manager, through advapi32. Entries are encrypted for the
// signed-in Windows account and stay on this computer.
import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:hqplugin/src/secrets/secret_store.dart';

const int _credTypeGeneric = 1;

/// CRED_PERSIST_LOCAL_MACHINE: kept after sign-out, never roamed.
const int _credPersistLocalMachine = 2;
const int _errorNotFound = 1168;

/// CREDENTIALW (wincred.h).
final class CredentialW extends Struct {
  @Uint32()
  external int flags;
  @Uint32()
  external int type;
  external Pointer<Utf16> targetName;
  external Pointer<Utf16> comment;
  @Uint32()
  external int lastWrittenLow;
  @Uint32()
  external int lastWrittenHigh;
  @Uint32()
  external int credentialBlobSize;
  external Pointer<Uint8> credentialBlob;
  @Uint32()
  external int persist;
  @Uint32()
  external int attributeCount;
  external Pointer<Void> attributes;
  external Pointer<Utf16> targetAlias;
  external Pointer<Utf16> userName;
}

class WindowsCredentialStore implements SecretStore {
  @override
  String get name => 'Windows Credential Manager';

  static String _target(String id) => '$kSecretService/$id';

  static final DynamicLibrary _advapi = DynamicLibrary.open('advapi32.dll');

  /// Take this before the call it is for: looking it up resets the error.
  static final int Function() _lastError = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<Uint32 Function(), int Function()>(
        'GetLastError',
        isLeaf: true,
      );
  static final _write = _advapi
      .lookupFunction<
        Int32 Function(Pointer<CredentialW>, Uint32),
        int Function(Pointer<CredentialW>, int)
      >('CredWriteW', isLeaf: true);
  static final _read = _advapi
      .lookupFunction<
        Int32 Function(
          Pointer<Utf16>,
          Uint32,
          Uint32,
          Pointer<Pointer<CredentialW>>,
        ),
        int Function(Pointer<Utf16>, int, int, Pointer<Pointer<CredentialW>>)
      >('CredReadW', isLeaf: true);
  static final _delete = _advapi
      .lookupFunction<
        Int32 Function(Pointer<Utf16>, Uint32, Uint32),
        int Function(Pointer<Utf16>, int, int)
      >('CredDeleteW', isLeaf: true);
  static final _free = _advapi
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('CredFree', isLeaf: true);

  @override
  Future<void> write(String id, String secret) async => using((arena) {
    final lastError = _lastError;
    final blob = utf8.encode(secret);
    final bytes = arena<Uint8>(blob.length)
      ..asTypedList(blob.length).setAll(0, blob);
    final credential = arena<CredentialW>();
    credential.ref
      ..flags = 0
      ..type = _credTypeGeneric
      ..targetName = _target(id).toNativeUtf16(allocator: arena)
      ..comment = kSecretLabel.toNativeUtf16(allocator: arena)
      ..lastWrittenLow = 0
      ..lastWrittenHigh = 0
      ..credentialBlobSize = blob.length
      ..credentialBlob = bytes
      ..persist = _credPersistLocalMachine
      ..attributeCount = 0
      ..attributes = nullptr
      ..targetAlias = nullptr
      ..userName = id.toNativeUtf16(allocator: arena);
    if (_write(credential, 0) == 0) throw _failure('save to', lastError());
  });

  @override
  Future<String?> read(String id) async => using((arena) {
    final lastError = _lastError;
    final out = arena<Pointer<CredentialW>>();
    final target = _target(id).toNativeUtf16(allocator: arena);
    if (_read(target, _credTypeGeneric, 0, out) == 0) {
      final error = lastError();
      if (error == _errorNotFound) return null;
      throw _failure('read from', error);
    }
    try {
      final c = out.value.ref;
      return utf8.decode(
        c.credentialBlob.asTypedList(c.credentialBlobSize).toList(),
      );
    } finally {
      _free(out.value.cast());
    }
  });

  @override
  Future<void> delete(String id) async => using((arena) {
    final lastError = _lastError;
    final target = _target(id).toNativeUtf16(allocator: arena);
    if (_delete(target, _credTypeGeneric, 0) == 0) {
      final error = lastError();
      if (error != _errorNotFound) throw _failure('delete from', error);
    }
  });

  SecretStoreException _failure(String what, int error) =>
      SecretStoreException('could not $what $name: Windows error $error');
}
