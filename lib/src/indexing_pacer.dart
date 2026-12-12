/// A device's heat on Apple's four-step scale, which the indexing pause
/// rules use on every platform.
enum ThermalState {
  /// No action needed.
  nominal,

  /// Slightly raised. Apple asks apps to defer work the user is not waiting
  /// for from this state on.
  fair,

  /// High. The system slows the CPU down.
  serious,

  /// Critical. The system is cutting performance hard.
  critical;

  /// `ProcessInfo.thermalState.rawValue` on iOS and macOS: 0 nominal,
  /// 1 fair, 2 serious, 3 critical.
  static ThermalState apple(int rawValue) => values[rawValue];

  /// `PowerManager.getCurrentThermalStatus()` on Android. None and light
  /// count as [nominal], moderate as [fair], severe as [serious], and
  /// critical, emergency and shutdown as [critical], so the same rules
  /// pause at moderate and resume at light or below.
  static ThermalState android(int status) => switch (status) {
    <= 1 => nominal,
    2 => fair,
    3 => serious,
    _ => critical,
  };
}

/// The readings [IndexingPacer] decides on, taken by the app from the
/// platform.
final class DeviceConditions {
  /// Conditions with [thermal] heat; the rest default to a charging device
  /// with a full battery, power saving off and memory not read.
  const DeviceConditions({
    required this.thermal,
    this.powerSaving = false,
    this.batteryLevel = 1,
    this.charging = true,
    this.availableMemoryMb,
    this.lowMemory = false,
  });

  /// The device's heat.
  final ThermalState thermal;

  /// Low Power Mode on iOS and macOS, battery saver on Android.
  final bool powerSaving;

  /// Battery charge from 0 to 1.
  final double batteryLevel;

  /// Whether the device is on external power.
  final bool charging;

  /// Memory this app can still use, in MiB, read as `DeviceFacts` reads
  /// it; null when the platform does not report it.
  final int? availableMemoryMb;

  /// `ActivityManager.MemoryInfo.lowMemory` on Android; false elsewhere.
  final bool lowMemory;
}

/// Why indexing is paused.
enum PauseReason {
  /// The device is above [ThermalState.nominal], or has been within
  /// [IndexingPacer.coolDown].
  heat,

  /// Low Power Mode or battery saver is on.
  powerSaving,

  /// The battery is under [IndexingPacer.lowBattery] and not charging.
  lowBattery,

  /// Android reports low memory, or less than
  /// [IndexingPacer.minAvailableMemoryMb] is free.
  lowMemory,
}

/// Decides from [DeviceConditions] whether indexing runs or pauses, so it
/// stays cool and spares the battery.
///
/// Indexing pauses when memory runs low, at [ThermalState.fair] (Android
/// moderate) or above, in power saving, and on a low battery that is not
/// charging. A memory pause ends as soon as memory is back; close the
/// worker during it, so the load's capability check decides when it comes
/// back. After heat it resumes only once the device has read
/// [ThermalState.nominal] for [coolDown], counted from the first nominal
/// reading. Pass each pause to `SemanticPageIndex.pause`,
/// which holds after the page being embedded:
///
/// ```dart
/// pacer.update(conditions) == null ? indexer.resume() : indexer.pause();
/// ```
///
/// Call [update] on every platform change and at least every 30 seconds,
/// so a heat pause ends on time.
final class IndexingPacer {
  /// A pacer that waits [coolDown] after heat, pauses under [lowBattery],
  /// and pauses under [minAvailableMemoryMb] when it is given. [clock] is
  /// for tests.
  IndexingPacer({
    this.coolDown = const Duration(minutes: 2),
    this.lowBattery = 0.2,
    this.minAvailableMemoryMb,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// How long the device must read nominal before a heat pause ends.
  final Duration coolDown;

  /// The battery level under which indexing pauses when not charging.
  final double lowBattery;

  /// The free memory, in MiB, under which indexing pauses; null never
  /// pauses for it. `SemanticCapability.minIndexingMemoryMb` holds the
  /// measured levels.
  final int? minAvailableMemoryMb;

  final DateTime Function() _clock;
  bool _cooling = false;
  DateTime? _nominalSince;
  PauseReason? _pausedFor;

  /// Why the last [update] paused, or null if it let indexing run.
  PauseReason? get pausedFor => _pausedFor;

  /// Records [conditions] and returns why indexing should pause, or null
  /// if it should run.
  PauseReason? update(DeviceConditions conditions) {
    final now = _clock();
    if (conditions.thermal != ThermalState.nominal) {
      _cooling = true;
      _nominalSince = null;
    } else if (_cooling) {
      _nominalSince ??= now;
      _cooling = now.difference(_nominalSince!) < coolDown;
    }
    final available = conditions.availableMemoryMb;
    final floor = minAvailableMemoryMb;
    final lowMemory =
        conditions.lowMemory ||
        (available != null && floor != null && available < floor);
    return _pausedFor = lowMemory
        ? PauseReason.lowMemory
        : _cooling
        ? PauseReason.heat
        : conditions.powerSaving
        ? PauseReason.powerSaving
        : !conditions.charging && conditions.batteryLevel < lowBattery
        ? PauseReason.lowBattery
        : null;
  }
}
