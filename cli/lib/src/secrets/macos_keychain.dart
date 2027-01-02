// The macOS login keychain, through Security.framework.
//
// Called directly rather than through the `security` tool: an item belongs to
// the program that made it, so macOS asks the user before any other program
// reads it. An item made by `security` would be readable by every script that
// can run `security`.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:hqplugin/src/secrets/secret_store.dart';

typedef _Ref = Pointer<Void>;

const int _success = 0;
const int _itemNotFound = -25300;
const int _interactionNotAllowed = -25308;
const int _userCanceled = -128;
const int _authFailed = -25293;
const int _utf8Encoding = 0x08000100;

class MacOsKeychain implements SecretStore {
  /// [keychainPath] selects a keychain file other than the login keychain
  /// (the tests use a temporary one).
  MacOsKeychain({this.keychainPath});

  final String? keychainPath;

  @override
  String get name => 'the macOS keychain';

  @override
  Future<void> write(String id, String secret) async => _scope((cf) {
    final keychain = _openKeychain(cf);
    final status = cf.itemAdd(
      cf.dictionary({
        ..._entry(cf, id),
        cf.constant('kSecAttrLabel'): cf.string(kSecretLabel),
        cf.constant('kSecValueData'): cf.data(utf8.encode(secret)),
        if (keychain != null) cf.constant('kSecUseKeychain'): keychain,
      }),
      nullptr,
    );
    if (status != _success) throw _failure('save to', status);
  });

  @override
  Future<String?> read(String id) async => _scope((cf) {
    final out = cf.arena<_Ref>();
    final status = cf.itemCopyMatching(
      cf.dictionary({
        ..._entry(cf, id),
        ..._searchIn(cf),
        cf.constant('kSecReturnData'): cf.constant('kCFBooleanTrue'),
        cf.constant('kSecMatchLimit'): cf.constant('kSecMatchLimitOne'),
      }),
      out,
    );
    if (status == _itemNotFound) return null;
    if (status != _success) throw _failure('read from', status);
    final data = cf.own(out.value);
    return utf8.decode(
      cf.dataBytes(data).asTypedList(cf.dataLength(data)).toList(),
    );
  });

  @override
  Future<void> delete(String id) async => _scope((cf) {
    final status = cf.itemDelete(
      cf.dictionary({..._entry(cf, id), ..._searchIn(cf)}),
    );
    if (status != _success && status != _itemNotFound) {
      throw _failure('delete from', status);
    }
  });

  Map<_Ref, _Ref> _entry(_Cf cf, String id) => {
    cf.constant('kSecClass'): cf.constant('kSecClassGenericPassword'),
    cf.constant('kSecAttrService'): cf.string(kSecretService),
    cf.constant('kSecAttrAccount'): cf.string(id),
  };

  Map<_Ref, _Ref> _searchIn(_Cf cf) {
    final keychain = _openKeychain(cf);
    return keychain == null
        ? const {}
        : {
            cf.constant('kSecMatchSearchList'): cf.array([keychain]),
          };
  }

  _Ref? _openKeychain(_Cf cf) {
    final path = keychainPath;
    if (path == null) return null;
    // macOS accepts a path to nothing and then uses the login keychain.
    if (!File(path).existsSync()) {
      throw SecretStoreException('could not open $name: no file $path');
    }
    final out = cf.arena<_Ref>();
    final status = cf.keychainOpen(path.toNativeUtf8(allocator: cf.arena), out);
    if (status != _success) throw _failure('open', status);
    return cf.own(out.value);
  }

  SecretStoreException _failure(String what, int status) {
    final why = switch (status) {
      _interactionNotAllowed =>
        'it is locked, or this session cannot show a prompt (for example '
            'over SSH)',
      _userCanceled => 'the request was declined',
      _authFailed => 'access was refused',
      _ => 'error $status',
    };
    return SecretStoreException('could not $what $name: $why');
  }

  T _scope<T>(T Function(_Cf cf) body) => using((arena) {
    final cf = _Cf(arena);
    try {
      return body(cf);
    } finally {
      cf.releaseAll();
    }
  });
}

/// The CoreFoundation and Security calls used above. Everything created
/// through it is released by [releaseAll].
class _Cf {
  _Cf(this.arena);

  final Arena arena;
  final List<_Ref> _owned = [];

  static final DynamicLibrary _cf = DynamicLibrary.open(
    '/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation',
  );
  static final DynamicLibrary _sec = DynamicLibrary.open(
    '/System/Library/Frameworks/Security.framework/Security',
  );

  static final _release = _cf
      .lookupFunction<Void Function(_Ref), void Function(_Ref)>('CFRelease');
  static final _stringCreate = _cf
      .lookupFunction<
        _Ref Function(_Ref, Pointer<Uint8>, Long, Uint32, Uint8),
        _Ref Function(_Ref, Pointer<Uint8>, int, int, int)
      >('CFStringCreateWithBytes');
  static final _dataCreate = _cf
      .lookupFunction<
        _Ref Function(_Ref, Pointer<Uint8>, Long),
        _Ref Function(_Ref, Pointer<Uint8>, int)
      >('CFDataCreate');
  static final _arrayCreate = _cf
      .lookupFunction<
        _Ref Function(_Ref, Pointer<_Ref>, Long, _Ref),
        _Ref Function(_Ref, Pointer<_Ref>, int, _Ref)
      >('CFArrayCreate');
  static final _dictionaryCreate = _cf
      .lookupFunction<
        _Ref Function(_Ref, Pointer<_Ref>, Pointer<_Ref>, Long, _Ref, _Ref),
        _Ref Function(_Ref, Pointer<_Ref>, Pointer<_Ref>, int, _Ref, _Ref)
      >('CFDictionaryCreate');

  final dataBytes = _cf
      .lookupFunction<
        Pointer<Uint8> Function(_Ref),
        Pointer<Uint8> Function(_Ref)
      >('CFDataGetBytePtr');
  final dataLength = _cf
      .lookupFunction<Long Function(_Ref), int Function(_Ref)>(
        'CFDataGetLength',
      );
  final itemAdd = _sec
      .lookupFunction<
        Int32 Function(_Ref, Pointer<_Ref>),
        int Function(_Ref, Pointer<_Ref>)
      >('SecItemAdd');
  final itemCopyMatching = _sec
      .lookupFunction<
        Int32 Function(_Ref, Pointer<_Ref>),
        int Function(_Ref, Pointer<_Ref>)
      >('SecItemCopyMatching');
  final itemDelete = _sec
      .lookupFunction<Int32 Function(_Ref), int Function(_Ref)>(
        'SecItemDelete',
      );
  final keychainOpen = _sec
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Pointer<_Ref>),
        int Function(Pointer<Utf8>, Pointer<_Ref>)
      >('SecKeychainOpen');

  /// The value of a `kSec...` or `kCF...` constant, which both frameworks
  /// export as a variable.
  _Ref constant(String name) =>
      (name.startsWith('kCF') ? _cf : _sec).lookup<_Ref>(name).value;

  _Ref own(_Ref ref) {
    if (ref == nullptr) {
      throw const SecretStoreException('the macOS keychain call failed');
    }
    _owned.add(ref);
    return ref;
  }

  _Ref string(String s) {
    final bytes = utf8.encode(s);
    return own(
      _stringCreate(nullptr, _copy(bytes), bytes.length, _utf8Encoding, 0),
    );
  }

  _Ref data(Uint8List bytes) =>
      own(_dataCreate(nullptr, _copy(bytes), bytes.length));

  _Ref array(List<_Ref> items) => own(
    _arrayCreate(
      nullptr,
      _refs(items),
      items.length,
      _cf.lookup<Void>('kCFTypeArrayCallBacks'),
    ),
  );

  _Ref dictionary(Map<_Ref, _Ref> entries) => own(
    _dictionaryCreate(
      nullptr,
      _refs(entries.keys.toList()),
      _refs(entries.values.toList()),
      entries.length,
      _cf.lookup<Void>('kCFTypeDictionaryKeyCallBacks'),
      _cf.lookup<Void>('kCFTypeDictionaryValueCallBacks'),
    ),
  );

  Pointer<_Ref> _refs(List<_Ref> refs) {
    final p = arena<_Ref>(refs.isEmpty ? 1 : refs.length);
    for (var i = 0; i < refs.length; i++) {
      p[i] = refs[i];
    }
    return p;
  }

  Pointer<Uint8> _copy(List<int> bytes) {
    final p = arena<Uint8>(bytes.isEmpty ? 1 : bytes.length);
    p.asTypedList(bytes.length).setAll(0, bytes);
    return p;
  }

  void releaseAll() {
    for (final ref in _owned.reversed) {
      _release(ref);
    }
    _owned.clear();
  }
}
