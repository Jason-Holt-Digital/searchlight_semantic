import 'package:searchlight_semantic/searchlight_semantic.dart';
import 'package:test/test.dart';

void main() {
  const iPhone = DeviceFacts(
    platform: DevicePlatform.iOS,
    architecture: CpuArchitecture.arm64,
    osVersion: 18,
    totalMemoryMb: 5719,
    availableMemoryMb: 2900,
  );
  const a142 = DeviceFacts(
    platform: DevicePlatform.android,
    architecture: CpuArchitecture.arm64,
    osVersion: 36,
    totalMemoryMb: 7577,
    availableMemoryMb: 2400,
  );

  DeviceFacts like(
    DeviceFacts base, {
    CpuArchitecture? architecture,
    int? osVersion,
    int? totalMemoryMb,
    int? availableMemoryMb,
    bool? lowMemory,
  }) => DeviceFacts(
    platform: base.platform,
    architecture: architecture ?? base.architecture,
    osVersion: osVersion ?? base.osVersion,
    totalMemoryMb: totalMemoryMb ?? base.totalMemoryMb,
    availableMemoryMb: availableMemoryMb ?? base.availableMemoryMb,
    lowMemory: lowMemory ?? base.lowMemory,
  );

  final cases = <String, (DeviceFacts, CapabilityProblem?, String?)>{
    'iPhone 14 Pro': (iPhone, null, null),
    'Nothing A142': (a142, null, null),
    'a nominal 3 GB Android phone': (
      like(a142, totalMemoryMb: 2780, availableMemoryMb: 900),
      null,
      null,
    ),
    '2 GB Android phone': (
      like(a142, totalMemoryMb: 1930),
      CapabilityProblem.totalMemory,
      'This device has 2 GB of memory; semantic search needs 3 GB.',
    ),
    'armv7 Android phone': (
      like(a142, architecture: CpuArchitecture.armv7),
      CapabilityProblem.architecture,
      "Semantic search doesn't run on this device's processor (armv7).",
    ),
    'iOS 16': (
      like(iPhone, osVersion: 16),
      CapabilityProblem.osVersion,
      'Semantic search needs iOS 17 or later.',
    ),
    'Android 7 (API 25)': (
      like(a142, osVersion: 25),
      CapabilityProblem.osVersion,
      'Semantic search needs Android 8 or later.',
    ),
    'iPhone with little memory free': (
      like(iPhone, availableMemoryMb: 399),
      CapabilityProblem.availableMemory,
      'Only 399 MB of memory is free; semantic search needs 400 MB. '
          'Close other apps and try again.',
    ),
    'Android with little memory free': (
      like(a142, availableMemoryMb: 649),
      CapabilityProblem.availableMemory,
      'Only 649 MB of memory is free; semantic search needs 650 MB. '
          'Close other apps and try again.',
    ),
    'Android lowMemory set': (
      like(a142, lowMemory: true),
      CapabilityProblem.lowMemory,
      'The device is low on memory. Close other apps and try again.',
    ),
    'Intel Mac': (
      const DeviceFacts(
        platform: DevicePlatform.macOS,
        architecture: CpuArchitecture.x64,
        osVersion: 15,
        totalMemoryMb: 16384,
        availableMemoryMb: 8000,
      ),
      CapabilityProblem.architecture,
      "Semantic search doesn't run on this device's processor (x64).",
    ),
    'Linux aarch64 with no OS minimum': (
      const DeviceFacts(
        platform: DevicePlatform.linux,
        architecture: CpuArchitecture.arm64,
        osVersion: 0,
        totalMemoryMb: 8192,
        availableMemoryMb: 4000,
      ),
      null,
      null,
    ),
  };

  for (final MapEntry(key: name, value: (facts, problem, reason))
      in cases.entries) {
    test(name, () {
      final result = SemanticCapability.check(facts);
      expect(result.problem, problem);
      expect(result.reason, reason);
      expect(result.isSupported, problem == null);
    });
  }

  test('the available-memory floors are the boundary', () {
    for (final (facts, floor) in [
      (iPhone, SemanticCapability.minAvailableMemoryMb[DevicePlatform.iOS]!),
      (a142, SemanticCapability.minAvailableMemoryMb[DevicePlatform.android]!),
    ]) {
      expect(
        SemanticCapability.check(like(facts, availableMemoryMb: floor))
            .isSupported,
        isTrue,
      );
      expect(
        SemanticCapability.check(like(facts, availableMemoryMb: floor - 1))
            .problem,
        CapabilityProblem.availableMemory,
      );
    }
  });
}
