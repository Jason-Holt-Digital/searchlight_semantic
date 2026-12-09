import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart' show MethodChannel;

/// Process memory in MB, read the way the plan names it: `phys_footprint`
/// (and the kernel's lifetime peak of it) on Apple platforms, `VmRSS` and
/// `VmHWM` on Android. `availableMb` is what the OS says this process can
/// still use: `os_proc_available_memory` on iOS, `MemAvailable` on Android.
/// On Android, [androidMemoryInfo] adds `ActivityManager.MemoryInfo`, the
/// figure the plan's capability check reads.
final class Memory {
  const Memory({
    required this.currentMb,
    required this.peakMb,
    required this.availableMb,
    this.totalMb,
  });

  factory Memory.read() => Platform.isAndroid ? _android() : _apple();

  final int currentMb;
  final int peakMb;
  final int? availableMb;
  final int? totalMb;

  Map<String, int?> toJson() => {
    'currentMb': currentMb,
    'peakMb': peakMb,
    'availableMb': availableMb,
    'totalMb': totalMb,
  };

  /// `ActivityManager.MemoryInfo` (availMem, threshold, lowMemory) from
  /// the platform side; null off Android.
  static Future<Map<String, Object?>?> androidMemoryInfo() async {
    if (!Platform.isAndroid) return null;
    return (await _device.invokeMapMethod<String, Object?>('memInfo'))!;
  }

  static const _device = MethodChannel('semf/device');

  static Memory _android() {
    int field(String text, String name) => int.parse(
      RegExp('^$name:\\s+(\\d+) kB', multiLine: true).firstMatch(text)![1]!,
    );
    final status = File('/proc/self/status').readAsStringSync();
    final info = File('/proc/meminfo').readAsStringSync();
    return Memory(
      currentMb: field(status, 'VmRSS') >> 10,
      peakMb: field(status, 'VmHWM') >> 10,
      availableMb: field(info, 'MemAvailable') >> 10,
      totalMb: field(info, 'MemTotal') >> 10,
    );
  }

  static final _process = DynamicLibrary.process();
  static final _taskInfo = _process
      .lookupFunction<
        Int32 Function(Uint32, Int32, Pointer<Uint8>, Pointer<Uint32>),
        int Function(int, int, Pointer<Uint8>, Pointer<Uint32>)
      >('task_info');
  static final _self = _process.lookup<Uint32>('mach_task_self_');
  static final int Function()? _available = Platform.isIOS
      ? _process.lookupFunction<Size Function(), int Function()>(
          'os_proc_available_memory',
        )
      : null;

  // task_vm_info_data_t: phys_footprint at byte 144 (rev 1),
  // ledger_phys_footprint_peak at byte 168 (rev 2).
  static const _taskVmInfo = 22;

  static Memory _apple() {
    final buffer = calloc<Uint8>(1024);
    final count = calloc<Uint32>()..value = 256;
    try {
      final kr = _taskInfo(_self.value, _taskVmInfo, buffer, count);
      if (kr != 0) throw StateError('task_info failed: $kr');
      final data = buffer.cast<Uint64>();
      return Memory(
        currentMb: data[144 ~/ 8] >> 20,
        peakMb: data[168 ~/ 8] >> 20,
        availableMb: _available == null ? null : _available!() >> 20,
      );
    } finally {
      calloc
        ..free(buffer)
        ..free(count);
    }
  }
}
