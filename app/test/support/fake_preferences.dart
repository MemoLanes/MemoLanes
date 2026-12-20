import 'dart:ffi';

// MMKV exposes its platform fake through transitive packages.
// ignore: depend_on_referenced_packages
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memolanes/common/mmkv_util.dart';
// ignore: depend_on_referenced_packages
import 'package:mmkv_platform_interface/mmkv_platform_interface.dart';

class FakePreferences extends MMKVPluginPlatform {
  final values = <String, Object>{};
  String? failedKey;
  final _strings = Arena();

  Future<void> install() async {
    MMKVPluginPlatform.instance = this;
    addTearDown(_strings.releaseAll);
    await MMKVUtil.init();
  }

  @override
  Future<String> getApplicationDocumentsPath() async => '/test';

  @override
  Future<String> initialize(
    String rootDir, {
    String? groupDir,
    int logLevel = 1,
    Pointer<NativeFunction<LogCallbackWrap>>? logHandler,
  }) async => rootDir;

  @override
  Pointer<Void> Function(
    int,
    Pointer<Utf8>,
    int,
    int,
    int,
    int,
    int,
    int,
    int,
    int,
  )
  getDefaultMMKVFunc() =>
      (_, _, _, _, _, _, _, _, _, _) => Pointer<Void>.fromAddress(1);

  @override
  int Function(Pointer<Void>, Pointer<Utf8>, int) encodeBoolFunc() =>
      (_, key, value) {
        final name = key.toDartString();
        if (name == failedKey) return 0;
        values[name] = value != 0;
        return 1;
      };

  @override
  int Function(Pointer<Void>, Pointer<Utf8>, int) decodeBoolFunc() =>
      (_, key, fallback) =>
          ((values[key.toDartString()] as bool?) ?? (fallback != 0)) ? 1 : 0;

  @override
  int Function(Pointer<Void>, Pointer<Utf8>, int) encodeInt64Func() =>
      (_, key, value) {
        final name = key.toDartString();
        if (name == failedKey) return 0;
        values[name] = value;
        return 1;
      };

  @override
  int Function(Pointer<Void>, Pointer<Utf8>, int) decodeInt64Func() =>
      (_, key, fallback) => (values[key.toDartString()] as int?) ?? fallback;

  @override
  int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Uint8>, int)
  encodeBytesFunc() => (_, key, bytes, length) {
    final name = key.toDartString();
    if (name == failedKey) return 0;
    values[name] = bytes.cast<Utf8>().toDartString(length: length);
    return 1;
  };

  @override
  Pointer<Uint8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Uint64>)
  decodeBytesFunc() => (_, key, length) {
    final value = values[key.toDartString()] as String?;
    if (value == null) return nullptr;
    final bytes = value.toNativeUtf8(allocator: _strings);
    length.value = bytes.length;
    return bytes.cast<Uint8>();
  };

  @override
  void Function(Pointer) freePtrFunc() => _strings.free;
}
