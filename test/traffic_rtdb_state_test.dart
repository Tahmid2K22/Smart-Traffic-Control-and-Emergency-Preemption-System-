import 'package:e_ambulance/services/traffic_rtdb_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TrafficRtdbState liveness', () {
    test('isFresh and ambulanceLatched are false when no status timestamp exists', () {
      const state = TrafficRtdbState(
        mode: 'auto',
        phase: 'green',
        lights: {'north': 'green'},
        priority: 'ambulance',
        updated: null,
        receivedAt: null,
      );

      expect(state.isFresh, isFalse);
      expect(state.ambulanceLatched, isFalse);
    });

    test('isFresh and ambulanceLatched are true for recent receivedAt', () {
      final state = TrafficRtdbState(
        mode: 'auto',
        phase: 'green',
        lights: const {'north': 'green'},
        priority: 'ambulance',
        updated: DateTime.fromMillisecondsSinceEpoch(1000),
        receivedAt: DateTime.now().subtract(const Duration(seconds: 5)),
      );

      expect(state.isFresh, isTrue);
      expect(state.ambulanceLatched, isTrue);
    });

    test('isFresh and ambulanceLatched expire after 15 seconds', () {
      final state = TrafficRtdbState(
        mode: 'auto',
        phase: 'all_red',
        lights: const {'north': 'red'},
        priority: 'ambulance',
        updated: DateTime.now().subtract(const Duration(seconds: 25)),
        receivedAt: DateTime.now().subtract(const Duration(seconds: 25)),
      );

      expect(state.isFresh, isFalse);
      expect(state.ambulanceLatched, isFalse);
    });

    test('fromMap does not invent a receive time (one-shot reads)', () {
      final state = TrafficRtdbState.fromMap({
        'mode': 'auto',
        'phase': 'green',
        'priority': 'ambulance',
        'updated': 1700000000,
        'lights': {'north': 'green', 'east': 'red'},
      });

      expect(state.receivedAt, isNull);
      expect(state.updated, isNotNull);
      // A long-stale payload must not read as a live board.
      expect(state.isFresh, isFalse);
      expect(state.ambulanceLatched, isFalse);
      expect(state.lightFor('north'), 'green');
      expect(state.lightFor('west'), 'unknown');
    });

    test('fromMap liveness for one-shot reads comes from the board stamp', () {
      final nowSeconds =
          DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final state = TrafficRtdbState.fromMap({
        'mode': 'auto',
        'phase': 'green',
        'priority': 'ambulance',
        'updated': nowSeconds,
        'lights': {'north': 'green'},
      });

      expect(state.receivedAt, isNull);
      expect(state.isFresh, isTrue);
      expect(state.ambulanceLatched, isTrue);
    });

    test('fromMap accepts an explicit receive time for live pushes', () {
      final nowSeconds =
          DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final state = TrafficRtdbState.fromMap(
        {
          'mode': 'auto',
          'phase': 'green',
          'priority': 'ambulance',
          'updated': nowSeconds,
          'lights': {'north': 'green'},
        },
        receivedAt: DateTime.now(),
      );

      expect(state.receivedAt, isNotNull);
      expect(state.isFresh, isTrue);
      expect(state.ambulanceLatched, isTrue);
    });
  });
}
