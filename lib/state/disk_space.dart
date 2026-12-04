import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:win32/win32.dart';

/// Below this the downloaders stop with a "low storage" notice (same value as Downloads.kt).
const minFreeBytes = 300 * 1024 * 1024;

const _ch = MethodChannel('pudim/downloads');

/// Free space for the app on the volume of [path], in bytes; null where it cannot be read
/// (only Android and Windows answer; the storage screen then hides the line).
Future<int?> freeBytes(String path) async {
  try {
    if (Platform.isAndroid) {
      final v = await _ch.invokeMethod<int>('freeBytes', {'dir': path});
      return v;
    }
    if (Platform.isWindows) return _windowsFree(path);
  } catch (_) {}
  return null;
}

int? _windowsFree(String path) => using((arena) {
  final free = arena<Uint64>();
  final ok = GetDiskFreeSpaceEx(
    PCWSTR(path.toNativeUtf16(allocator: arena)),
    free,
    null,
    null,
  );
  return ok.value ? free.value : null;
});
