import 'dart:async';

import 'package:e_ambulance/services/map_search_service.dart';
import 'package:e_ambulance/widgets/traffic_status_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('MapSearchService.classifyTraffic', () {
    test('returns clear when traffic duration is close to normal', () {
      final result = MapSearchService.classifyTraffic(
        normalSeconds: 600, // 10 min
        trafficSeconds: 630, // 10.5 min
      );
      expect(result.level, TrafficLevel.clear);
      expect(result.delayMinutes, 1);
    });

    test('clamps negative delay to zero', () {
      final result = MapSearchService.classifyTraffic(
        normalSeconds: 600,
        trafficSeconds: 540,
      );
      expect(result.level, TrafficLevel.clear);
      expect(result.delayMinutes, 0);
    });

    test('returns moderate for 15%-39% slowdown or >= 4 min delay', () {
      final result = MapSearchService.classifyTraffic(
        normalSeconds: 600, // 10 min
        trafficSeconds: 780, // 13 min (+30%)
      );
      expect(result.level, TrafficLevel.moderate);
      expect(result.delayMinutes, 3);
    });

    test('returns heavy for >= 40% slowdown or >= 10 min delay', () {
      final ratioHeavy = MapSearchService.classifyTraffic(
        normalSeconds: 600, // 10 min
        trafficSeconds: 900, // 15 min (+50%)
      );
      expect(ratioHeavy.level, TrafficLevel.heavy);
      expect(ratioHeavy.delayMinutes, 5);

      final delayHeavy = MapSearchService.classifyTraffic(
        normalSeconds: 3600, // 60 min
        trafficSeconds: 4200, // 70 min (+10 min)
      );
      expect(delayHeavy.level, TrafficLevel.heavy);
      expect(delayHeavy.delayMinutes, 10);
    });
  });

  group('DrivingRoute.hasTrafficJam', () {
    test('is true only when trafficLevel is heavy', () {
      const clearRoute = DrivingRoute(
        points: [LatLng(23.81, 90.41), LatLng(23.82, 90.42)],
        distanceKm: 2.0,
        durationMinutes: 6,
        trafficLevel: TrafficLevel.clear,
      );
      const jamRoute = DrivingRoute(
        points: [LatLng(23.81, 90.41), LatLng(23.82, 90.42)],
        distanceKm: 2.0,
        durationMinutes: 15,
        trafficLevel: TrafficLevel.heavy,
        trafficDelayMinutes: 9,
      );
      expect(clearRoute.hasTrafficJam, isFalse);
      expect(jamRoute.hasTrafficJam, isTrue);
    });
  });

  group('MapSearchService.getDrivingRoute traffic lookup', () {
    // OSRM payload the route geometry/duration falls back to.
    const osrmBody =
        '{"code":"Ok","routes":[{"distance":2000.0,"duration":600.0,'
        '"geometry":{"coordinates":[[90.41,23.81],[90.42,23.82]]}}]}';

    setUpAll(() {
      dotenv.testLoad(mergeWith: {'GOOGLE_MAPS_API_KEY': 'test-key'});
    });

    MapSearchService withClient(
      Future<http.Response> Function(http.Request request) handler,
    ) => MapSearchService(client: MockClient(handler));

    test('keeps the OSRM route when Google traffic times out', () async {
      var googleRequested = false;
      final service = withClient((request) async {
        if (request.url.host == 'maps.googleapis.com') {
          googleRequested = true;
          throw TimeoutException('Google Directions was too slow.');
        }
        return http.Response(osrmBody, 200);
      });
      addTearDown(service.dispose);

      final route = await service.getDrivingRoute(
        start: const LatLng(23.81, 90.41),
        destination: const LatLng(23.82, 90.42),
      );

      expect(googleRequested, isTrue);
      expect(route.distanceKm, 2.0);
      expect(route.durationMinutes, 10);
      expect(route.trafficLevel, TrafficLevel.unknown);
      expect(route.trafficDelayMinutes, 0);
      expect(route.points, hasLength(2));
    });

    test('keeps the OSRM route when Google traffic fails', () async {
      final service = withClient((request) async {
        if (request.url.host == 'maps.googleapis.com') {
          return http.Response('quota exceeded', 429);
        }
        return http.Response(osrmBody, 200);
      });
      addTearDown(service.dispose);

      final route = await service.getDrivingRoute(
        start: const LatLng(23.81, 90.41),
        destination: const LatLng(23.82, 90.42),
      );

      expect(route.durationMinutes, 10);
      expect(route.trafficLevel, TrafficLevel.unknown);
    });
  });

  group('TrafficStatusBadge', () {
    testWidgets('renders nothing for unknown traffic', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: TrafficStatusBadge(trafficLevel: TrafficLevel.unknown),
          ),
        ),
      );
      expect(find.byType(Text), findsNothing);
    });

    testWidgets('renders label and delay for heavy traffic jam', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: TrafficStatusBadge(
              trafficLevel: TrafficLevel.heavy,
              delayMinutes: 12,
            ),
          ),
        ),
      );
      expect(find.text('Heavy traffic jam (+12 min)'), findsOneWidget);
    });
  });
}
