/// The platforms semantic search can run on.
enum DevicePlatform {
  /// iPhone and iPad.
  iOS,

  /// Android phones and tablets.
  android,

  /// macOS.
  macOS,

  /// Windows.
  windows,

  /// Linux.
  linux,
}

/// CPU architectures as the capability check names them.
enum CpuArchitecture {
  /// 64-bit ARM, including Linux `aarch64`.
  arm64,

  /// 64-bit Intel and AMD.
  x64,

  /// 32-bit ARM.
  armv7,

  /// 32-bit Intel.
  x86,

  /// Anything else.
  other,
}

/// What the app reads natively before it downloads or loads the model.
final class DeviceFacts {
  /// Facts read from the device.
  const DeviceFacts({
    required this.platform,
    required this.architecture,
    required this.osVersion,
    required this.totalMemoryMb,
    required this.availableMemoryMb,
    this.lowMemory = false,
  });

  /// The platform the app runs on.
  final DevicePlatform platform;

  /// The CPU architecture the app runs on.
  final CpuArchitecture architecture;

  /// The major OS version; on Android, the API level.
  final int osVersion;

  /// Physical memory as the OS reports it, in MiB.
  final int totalMemoryMb;

  /// Memory this app can still use, in MiB: `os_proc_available_memory` on
  /// iOS, `ActivityManager.MemoryInfo.availMem` on Android, the system's
  /// available memory on desktop.
  final int availableMemoryMb;

  /// `ActivityManager.MemoryInfo.lowMemory` on Android; false elsewhere.
  final bool lowMemory;
}

/// Why a device cannot run semantic search now.
enum CapabilityProblem {
  /// The CPU architecture has no supported ONNX Runtime build.
  architecture,

  /// The OS is older than the minimum.
  osVersion,

  /// The device has too little physical memory.
  totalMemory,

  /// Too little memory is free right now.
  availableMemory,

  /// Android reports low memory.
  lowMemory,
}

/// The result of [SemanticCapability.check].
final class Capability {
  const Capability._(this.problem, this.reason);

  /// The device passes.
  static const supported = Capability._(null, null);

  /// Null when the device passes.
  final CapabilityProblem? problem;

  /// A sentence the reader can see; null when the device passes.
  final String? reason;

  /// Whether the device passes.
  bool get isSupported => problem == null;
}

/// The check that runs before the model is downloaded and before every
/// load. Run it again before each load, because available memory changes.
abstract final class SemanticCapability {
  /// Below this, the OS reports a nominal 2 GB device; nominal 3 GB devices
  /// report about 2.7 to 2.9 GiB after the kernel's share. No 2 or 3 GB
  /// device has been measured, so this follows the plan's 3 GB rule.
  static const minTotalMemoryMb = 2560;

  /// iOS: the iPhone 14 Pro survived a model load and 300 pages with 230 MB
  /// or more available (10 of 10) and was killed during the load at 170 and
  /// 196 MB (2 of 2). That workload added 311 MB of peak over the app just
  /// before the load. Full indexing added 379 MB over the app with the page
  /// index already open, and 403 MB over app start, counting the 24 MB the
  /// open page index takes. Taking the larger, the floor is 230 + 92 plus
  /// about 70 MB of margin.
  /// Android: the lowest level with no kill on the Nothing A142 (600 MB,
  /// model load and 300 pages) plus the 39 MB more that full indexing adds
  /// (275 against 236 MB `VmHWM`). Desktop: the iPhone's model-only peak
  /// plus a 150 MB margin; not measured on desktop.
  static const minAvailableMemoryMb = {
    DevicePlatform.iOS: 400,
    DevicePlatform.android: 650,
    DevicePlatform.macOS: 450,
    DevicePlatform.windows: 450,
    DevicePlatform.linux: 450,
  };

  /// The free memory, in MiB, under which indexing pauses once the model is
  /// loaded, for `IndexingPacer.minAvailableMemoryMb`; the app closes the
  /// worker during the pause, and loading it again needs
  /// [minAvailableMemoryMb]. Android: in full-indexing sweeps on the Nothing
  /// A142 with the split model, the last reading before each kill during
  /// indexing was 284 to 388 MB, and pausing here and closing the worker left 2 of 3 runs
  /// alive at a level that killed 3 of 4 without it. iOS: in the same sweep
  /// on an iPhone 14 Pro, runs were killed only once
  /// `os_proc_available_memory` reached 1 to 10 MB; pausing at 50 MB and
  /// closing the worker left 4 of 4 runs alive at levels that killed 3 of 3
  /// without it. Desktop platforms have not been measured and do not pause
  /// for memory.
  static const minIndexingMemoryMb = {
    DevicePlatform.iOS: 50,
    DevicePlatform.android: 400,
  };

  /// The oldest supported OS: a major version, or the Android API level.
  static const minOsVersion = {
    DevicePlatform.iOS: 17,
    DevicePlatform.android: 26,
    DevicePlatform.macOS: 14,
    DevicePlatform.windows: 10,
  };

  /// The CPU architectures each platform supports.
  static const architectures = {
    DevicePlatform.iOS: {CpuArchitecture.arm64},
    DevicePlatform.android: {CpuArchitecture.arm64, CpuArchitecture.x64},
    DevicePlatform.macOS: {CpuArchitecture.arm64},
    DevicePlatform.windows: {CpuArchitecture.x64, CpuArchitecture.arm64},
    DevicePlatform.linux: {CpuArchitecture.x64, CpuArchitecture.arm64},
  };

  static const _osNames = {
    DevicePlatform.iOS: 'iOS 17',
    DevicePlatform.android: 'Android 8',
    DevicePlatform.macOS: 'macOS 14',
    DevicePlatform.windows: 'Windows 10',
  };

  /// Checks [facts] against the thresholds above, in order: architecture,
  /// OS version, total memory, low memory, available memory.
  static Capability check(DeviceFacts facts) {
    final platform = facts.platform;
    if (!architectures[platform]!.contains(facts.architecture)) {
      return Capability._(
        CapabilityProblem.architecture,
        "Semantic search doesn't run on this device's processor "
        '(${facts.architecture.name}).',
      );
    }
    final minOs = minOsVersion[platform];
    if (minOs != null && facts.osVersion < minOs) {
      return Capability._(
        CapabilityProblem.osVersion,
        'Semantic search needs ${_osNames[platform]} or later.',
      );
    }
    if (facts.totalMemoryMb < minTotalMemoryMb) {
      final gb = (facts.totalMemoryMb / 1024).round();
      return Capability._(
        CapabilityProblem.totalMemory,
        'This device has $gb GB of memory; semantic search needs 3 GB.',
      );
    }
    if (facts.lowMemory) {
      return const Capability._(
        CapabilityProblem.lowMemory,
        'The device is low on memory. Close other apps and try again.',
      );
    }
    final minAvailable = minAvailableMemoryMb[platform]!;
    if (facts.availableMemoryMb < minAvailable) {
      return Capability._(
        CapabilityProblem.availableMemory,
        'Only ${facts.availableMemoryMb} MB of memory is free; semantic '
        'search needs $minAvailable MB. Close other apps and try again.',
      );
    }
    return Capability.supported;
  }
}
