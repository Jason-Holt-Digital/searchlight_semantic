import 'package:searchlight_semantic/searchlight_semantic.dart';
import 'package:test/test.dart';

void main() {
  const cool = DeviceConditions(thermal: ThermalState.nominal);
  const fair = DeviceConditions(thermal: ThermalState.fair);

  late DateTime now;
  late IndexingPacer pacer;
  setUp(() {
    now = DateTime(2026, 12, 10);
    pacer = IndexingPacer(clock: () => now);
  });

  test('runs while cool, charged and not power saving', () {
    expect(pacer.update(cool), isNull);
    expect(pacer.pausedFor, isNull);
  });

  test('pauses at fair and resumes after 2 minutes from the first nominal '
      'reading', () {
    expect(pacer.update(fair), PauseReason.heat);
    now = now.add(const Duration(seconds: 30));
    expect(pacer.update(cool), PauseReason.heat);
    now = now.add(const Duration(seconds: 119));
    expect(pacer.update(cool), PauseReason.heat);
    now = now.add(const Duration(seconds: 1));
    expect(pacer.update(cool), isNull);
  });

  test('a warm reading during the cool-down starts it again', () {
    pacer.update(fair);
    now = now.add(const Duration(seconds: 10));
    pacer.update(cool);
    now = now.add(const Duration(minutes: 1, seconds: 50));
    expect(pacer.update(fair), PauseReason.heat);
    now = now.add(const Duration(seconds: 10));
    expect(pacer.update(cool), PauseReason.heat);
    now = now.add(const Duration(minutes: 1, seconds: 59));
    expect(pacer.update(cool), PauseReason.heat);
    now = now.add(const Duration(seconds: 1));
    expect(pacer.update(cool), isNull);
  });

  test('pauses while warm even with no cool-down', () {
    final quick = IndexingPacer(coolDown: Duration.zero, clock: () => now);
    expect(quick.update(fair), PauseReason.heat);
    expect(quick.update(cool), isNull);
  });

  test('pauses in power saving and resumes as soon as it is off', () {
    expect(
      pacer.update(
        const DeviceConditions(
          thermal: ThermalState.nominal,
          powerSaving: true,
        ),
      ),
      PauseReason.powerSaving,
    );
    expect(pacer.update(cool), isNull);
  });

  test('pauses on a low battery only when not charging', () {
    DeviceConditions battery(double level, {required bool charging}) =>
        DeviceConditions(
          thermal: ThermalState.nominal,
          batteryLevel: level,
          charging: charging,
        );
    expect(pacer.update(battery(.19, charging: false)), PauseReason.lowBattery);
    expect(pacer.update(battery(.19, charging: true)), isNull);
    expect(pacer.update(battery(.2, charging: false)), isNull);
  });

  test('heat is reported ahead of the other reasons', () {
    expect(
      pacer.update(
        const DeviceConditions(
          thermal: ThermalState.serious,
          powerSaving: true,
          batteryLevel: .05,
          charging: false,
        ),
      ),
      PauseReason.heat,
    );
  });

  test('maps platform thermal readings to the shared scale', () {
    expect(
      [for (var s = 0; s < 4; s++) ThermalState.apple(s)],
      [
        ThermalState.nominal,
        ThermalState.fair,
        ThermalState.serious,
        ThermalState.critical,
      ],
    );
    expect(
      [for (var s = 0; s <= 6; s++) ThermalState.android(s)],
      [
        ThermalState.nominal,
        ThermalState.nominal,
        ThermalState.fair,
        ThermalState.serious,
        ThermalState.critical,
        ThermalState.critical,
        ThermalState.critical,
      ],
    );
  });

  group('memory', () {
    DeviceConditions free(int mb, {bool low = false}) => DeviceConditions(
      thermal: ThermalState.nominal,
      availableMemoryMb: mb,
      lowMemory: low,
    );

    test('pauses under the floor and resumes as soon as memory is back', () {
      final paced = IndexingPacer(minAvailableMemoryMb: 300, clock: () => now);
      expect(paced.update(free(299)), PauseReason.lowMemory);
      expect(paced.update(free(300)), isNull);
    });

    test("pauses when Android reports low memory, whatever is free", () {
      expect(pacer.update(free(4000, low: true)), PauseReason.lowMemory);
    });

    test('without a floor or a reading, free memory does not pause', () {
      expect(pacer.update(free(10)), isNull);
      final paced = IndexingPacer(minAvailableMemoryMb: 300, clock: () => now);
      expect(paced.update(cool), isNull);
    });

    test('names memory before heat, and the heat cool-down still runs', () {
      final paced = IndexingPacer(minAvailableMemoryMb: 300, clock: () => now);
      expect(
        paced.update(
          const DeviceConditions(
            thermal: ThermalState.fair,
            availableMemoryMb: 100,
          ),
        ),
        PauseReason.lowMemory,
      );
      expect(paced.update(free(1000)), PauseReason.heat);
      now = now.add(const Duration(minutes: 2));
      expect(paced.update(free(1000)), isNull);
    });
  });
}
