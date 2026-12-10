@TestOn('vm')
library;

import 'dart:io';

import 'package:searchlight_semantic/searchlight_semantic.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('load_guard'));
  tearDown(() => dir.deleteSync(recursive: true));

  /// A new guard on the same directory, as after a relaunch.
  SemanticLoadGuard relaunch() => SemanticLoadGuard(dir.path);

  test('a first launch is clear', () {
    expect(relaunch().state, LoadGuardState.clear);
  });

  test('a marker present at start reports an interrupted load', () {
    relaunch().begin();
    expect(relaunch().state, LoadGuardState.interrupted);
  });

  test('the first successful embed clears the marker', () {
    relaunch()
      ..begin()
      ..succeeded();
    expect(relaunch().state, LoadGuardState.clear);
    expect(dir.listSync(), isEmpty);
  });

  test('a successful retry after an interrupted load clears it', () {
    relaunch().begin();
    final guard = relaunch()
      ..begin()
      ..succeeded();
    expect(guard.state, LoadGuardState.clear);
    expect(relaunch().state, LoadGuardState.clear);
  });

  test('two failed loads in a row block further retries', () {
    relaunch().begin();
    relaunch().begin();
    final guard = relaunch();
    expect(guard.state, LoadGuardState.blocked);
    expect(guard.unfinishedLoads, 2);
    expect(guard.begin, throwsStateError);
  });

  test('a load that fails in-process counts like one that died', () {
    final guard = relaunch()..begin();
    expect(guard.state, LoadGuardState.interrupted);
    guard.begin();
    expect(guard.state, LoadGuardState.blocked);
    expect(relaunch().state, LoadGuardState.blocked);
  });

  test('an unparsable marker counts as one interrupted load', () {
    File('${dir.path}/${SemanticLoadGuard.markerName}').writeAsStringSync('');
    expect(relaunch().state, LoadGuardState.interrupted);
  });

  test('a marker that cannot be read counts as one interrupted load', () {
    final marker = File('${dir.path}/${SemanticLoadGuard.markerName}')
      ..writeAsStringSync('2');
    Process.runSync('chmod', ['000', marker.path]);
    addTearDown(() => Process.runSync('chmod', ['600', marker.path]));
    expect(relaunch().state, LoadGuardState.interrupted);
  });
}
