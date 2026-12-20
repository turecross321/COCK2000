import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show kIsWeb;

typedef _FfiCallNative = Pointer<Utf8Compat> Function(
  Pointer<Utf8Compat> method,
  Pointer<Utf8Compat> argsJson,
);
typedef _FfiFreeNative = Void Function(Pointer<Utf8Compat> ptr);

final class Utf8Compat extends Opaque {}

/// Minimal zero-dependency `dart:ffi` bridge to our compiled `libpp2000_ffi`
/// (`pp2000_ffi_call_json` / `pp2000_ffi_free_string`).
class RustFfiBridge {
  static RustFfiBridge? _instance;
  final DynamicLibrary _lib;
  late final _FfiCallNative _callJson;
  late final void Function(Pointer<Utf8Compat>) _freeString;

  RustFfiBridge._(this._lib) {
    _callJson = _lib
        .lookup<NativeFunction<_FfiCallNative>>('pp2000_ffi_call_json')
        .asFunction();
    _freeString = _lib
        .lookup<NativeFunction<_FfiFreeNative>>('pp2000_ffi_free_string')
        .asFunction();
  }

  static RustFfiBridge? tryLoad() {
    if (kIsWeb) return null;
    if (Platform.environment['FLUTTER_TEST'] == 'true') return null;
    if (_instance != null) return _instance;

    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = <String>[
      if (Platform.isLinux) ...[
        '$exeDir/lib/libpp2000_ffi.so',
        '$exeDir/libpp2000_ffi.so',
        '${Directory.current.path}/../target/release/libpp2000_ffi.so',
        '${Directory.current.path}/../target/debug/libpp2000_ffi.so',
        '/home/ture/.t3/projects/pp2000/target/release/libpp2000_ffi.so',
        '/home/ture/.t3/projects/pp2000/target/debug/libpp2000_ffi.so',
        'libpp2000_ffi.so',
      ],
      if (Platform.isWindows) ...[
        '$exeDir\\pp2000_ffi.dll',
        'pp2000_ffi.dll',
      ],
      if (Platform.isMacOS) ...[
        '$exeDir/../Frameworks/libpp2000_ffi.dylib',
        'libpp2000_ffi.dylib',
      ],
    ];

    for (final path in candidates) {
      try {
        if (!path.contains(Platform.pathSeparator) || File(path).existsSync()) {
          final lib = DynamicLibrary.open(path);
          _instance = RustFfiBridge._(lib);
          return _instance;
        }
      } catch (_) {}
    }
    return null;
  }

  /// Calls `pp2000_ffi_call_json(method, jsonEncode(args))` and decodes the JSON response.
  Map<String, dynamic> call(
    String method, [
    Map<String, dynamic> args = const {},
  ]) {
    final methodPtr = _toCString(method);
    final argsPtr = _toCString(jsonEncode(args));
    try {
      final resPtr = _callJson(methodPtr, argsPtr);
      if (resPtr == nullptr) {
        return {'ok': false, 'error': 'null FFI response'};
      }
      try {
        final raw = _fromCString(resPtr);
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          return decoded;
        }
        return {'ok': true, 'data': decoded};
      } finally {
        _freeString(resPtr);
      }
    } finally {
      _freeCString(methodPtr);
      _freeCString(argsPtr);
    }
  }

  /// Runs [call] on a background Dart isolate so blocking USB / OBD I/O never
  /// stalls the Flutter UI thread.
  static Future<Map<String, dynamic>?> callAsync(
    String method, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (kIsWeb || Platform.environment['FLUTTER_TEST'] == 'true') return null;
    return Isolate.run(() {
      final bridge = RustFfiBridge.tryLoad();
      if (bridge == null) return null;
      return bridge.call(method, args);
    });
  }

  /// Finds any plugged-in ACTIA PSA USB device (VID `103a`) on Linux via sysfs
  /// and requests temporary read/write access via `pkexec chmod 0666` so the
  /// user does not need a permanent `/etc/udev/rules.d/` rule.
  static Future<bool> grantLinuxActiaUsbAccess() async {
    if (kIsWeb || !Platform.isLinux) return false;
    final devNodes = _findLinuxActiaUsbNodes();
    if (devNodes.isEmpty) return false;
    try {
      final result = await Process.run(
        'pkexec',
        ['chmod', '0666', ...devNodes],
      );
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  static List<String> _findLinuxActiaUsbNodes() {
    final nodes = <String>[];
    final sysUsb = Directory('/sys/bus/usb/devices');
    if (!sysUsb.existsSync()) return nodes;
    for (final entry in sysUsb.listSync()) {
      if (entry is! Directory) continue;
      final vidFile = File('${entry.path}/idVendor');
      if (!vidFile.existsSync()) continue;
      try {
        final vid = vidFile.readAsStringSync().trim().toLowerCase();
        if (vid != '103a') continue;
        final bus = int.tryParse(
          File('${entry.path}/busnum').readAsStringSync().trim(),
        );
        final dev = int.tryParse(
          File('${entry.path}/devnum').readAsStringSync().trim(),
        );
        if (bus != null && dev != null) {
          final b = bus.toString().padLeft(3, '0');
          final d = dev.toString().padLeft(3, '0');
          final node = '/dev/bus/usb/$b/$d';
          if (File(node).existsSync()) {
            nodes.add(node);
          }
        }
      } catch (_) {}
    }
    return nodes;
  }

  // Lightweight libc malloc/free C-string helpers (no extra package:ffi needed!)
  static final DynamicLibrary _processLib = Platform.isWindows
      ? DynamicLibrary.open('msvcrt.dll')
      : DynamicLibrary.process();
  static final Pointer<Uint8> Function(int) _malloc = _processLib
      .lookup<NativeFunction<Pointer<Uint8> Function(IntPtr)>>('malloc')
      .asFunction();
  static final void Function(Pointer<Uint8>) _free = _processLib
      .lookup<NativeFunction<Void Function(Pointer<Uint8>)>>('free')
      .asFunction();

  static Pointer<Utf8Compat> _toCString(String s) {
    final bytes = utf8.encode(s);
    final ptr = _malloc(bytes.length + 1);
    final list = ptr.asTypedList(bytes.length + 1);
    list.setAll(0, bytes);
    list[bytes.length] = 0;
    return ptr.cast<Utf8Compat>();
  }

  static void _freeCString(Pointer<Utf8Compat> ptr) {
    _free(ptr.cast<Uint8>());
  }

  static String _fromCString(Pointer<Utf8Compat> ptr) {
    final u8 = ptr.cast<Uint8>();
    var len = 0;
    while (u8[len] != 0) {
      len++;
    }
    return utf8.decode(u8.asTypedList(len));
  }
}
