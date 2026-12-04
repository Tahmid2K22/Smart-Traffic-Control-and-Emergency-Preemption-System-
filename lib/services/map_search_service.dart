import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;

import '../constants/app_config.dart';

enum TrafficLevel {
  unknown,
  clear,
  moderate,
  heavy;

  String get label => switch (this) {
    TrafficLevel.unknown => 'Traffic unavailable',
    TrafficLevel.clear => 'Clear traffic',
    TrafficLevel.moderate => 'Moderate traffic',
    TrafficLevel.heavy => 'Heavy traffic jam',
  };
}

class MapSearchSuggestion {
  const MapSearchSuggestion({
    required this.displayName,
    required this.location,
  });

  final String displayName;
  final LatLng location;
}

class DrivingRoute {
  const DrivingRoute({
    required this.points,
    required this.distanceKm,
    required this.durationMinutes,
    this.trafficLevel = TrafficLevel.unknown,
    this.trafficDelayMinutes = 0,
  });

  final List<LatLng> points;
  final double distanceKm;
  final int durationMinutes;
  final TrafficLevel trafficLevel;
  final int trafficDelayMinutes;

  bool get hasTrafficJam => trafficLevel == TrafficLevel.heavy;
}

class MapSearchService {
  MapSearchService({http.Client? client})
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  static const _userAgent = 'EAmbulanceApp/1.0 (contact@ambulance.bd)';

  final http.Client _client;
  final bool _ownsClient;

  Future<List<MapSearchSuggestion>> search(String query) async {
    final uri = Uri.https(
      'nominatim.openstreetmap.org',
      '/search',
      <String, String>{
        'format': 'json',
        'q': query.trim(),
        'countrycodes': 'bd',
        'addressdetails': '1',
        'limit': '6',
      },
    );
    final response = await _client
        .get(uri, headers: {'User-Agent': _userAgent})
        .timeout(const Duration(seconds: 6));
    if (response.statusCode != 200) {
      throw HttpException('Nominatim returned ${response.statusCode}.');
    }

    final data = jsonDecode(response.body);
    if (data is! List) {
      throw const FormatException('Invalid Nominatim response.');
    }
    return data.whereType<Map<String, dynamic>>().map((item) {
      final latitude = double.tryParse(item['lat']?.toString() ?? '');
      final longitude = double.tryParse(item['lon']?.toString() ?? '');
      final displayName = item['display_name']?.toString();
      if (latitude == null ||
          longitude == null ||
          displayName == null ||
          displayName.isEmpty) {
        throw const FormatException(
          'Nominatim result has incomplete coordinates.',
        );
      }
      return MapSearchSuggestion(
        displayName: displayName,
        location: LatLng(latitude, longitude),
      );
    }).toList();
  }

  Future<DrivingRoute> getDrivingRoute({
    required LatLng start,
    required LatLng destination,
  }) async {
    final uri = Uri.https(
      'router.project-osrm.org',
      '/route/v1/driving/${start.longitude},${start.latitude};'
          '${destination.longitude},${destination.latitude}',
      <String, String>{
        'overview': 'full',
        'geometries': 'geojson',
      },
    );
    final response = await _client
        .get(uri, headers: {'User-Agent': _userAgent})
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw HttpException('Routing service returned ${response.statusCode}.');
    }

    final data = jsonDecode(response.body);
    if (data is! Map<String, dynamic> || data['code'] != 'Ok') {
      final code = data is Map<String, dynamic>
          ? data['code']?.toString()
          : null;
      throw FormatException(
        'Routing service returned no route${code == null ? '' : ' ($code)'}.',
      );
    }

    final routes = data['routes'];
    final route = routes is List && routes.isNotEmpty
        ? routes.first as Map<String, dynamic>?
        : null;
    final geometry = route?['geometry'];
    final coordinates = geometry is Map<String, dynamic>
        ? geometry['coordinates']
        : null;
    final distanceInMeters = (route?['distance'] as num?)?.toDouble();
    final durationInSeconds = (route?['duration'] as num?)?.toDouble();
    if (coordinates is! List ||
        distanceInMeters == null ||
        durationInSeconds == null) {
      throw const FormatException('Routing service returned an incomplete route.');
    }

    final points = coordinates
        .whereType<List>()
        .where((point) => point.length >= 2)
        .map((point) => LatLng(
              (point[1] as num).toDouble(),
              (point[0] as num).toDouble(),
            ))
        .toList();
    if (points.isEmpty) {
      throw const FormatException('Routing service returned no route geometry.');
    }

    var durationMinutes = (durationInSeconds / 60).round();
    var trafficLevel = TrafficLevel.unknown;
    var trafficDelayMinutes = 0;
    try {
      final google = await _getGoogleTrafficDuration(
        start: start,
        destination: destination,
      );
      durationMinutes = google.durationMinutes;
      trafficLevel = google.trafficLevel;
      trafficDelayMinutes = google.delayMinutes;
    } on TimeoutException {
      // Google was too slow: keep the OSRM estimate. A slow traffic lookup
      // must never cost the caller its route.
    } on Exception {
      // ...or returned an HTTP/network error
    } on StateError {
      // ...or key is missing
    }

    return DrivingRoute(
      points: points,
      distanceKm: distanceInMeters / 1000,
      durationMinutes: durationMinutes,
      trafficLevel: trafficLevel,
      trafficDelayMinutes: trafficDelayMinutes,
    );
  }

  /// Classifies route congestion by comparing live traffic duration against free-flow duration.
  static ({TrafficLevel level, int delayMinutes}) classifyTraffic({
    required double normalSeconds,
    required double trafficSeconds,
  }) {
    final delayMinutes = math.max(
      0,
      ((trafficSeconds - normalSeconds) / 60).round(),
    );
    final ratio = normalSeconds > 0 ? trafficSeconds / normalSeconds : 1.0;
    final level = (ratio >= 1.4 || delayMinutes >= 10)
        ? TrafficLevel.heavy
        : (ratio >= 1.15 || delayMinutes >= 4)
            ? TrafficLevel.moderate
            : TrafficLevel.clear;
    return (level: level, delayMinutes: delayMinutes);
  }

  Future<({int durationMinutes, TrafficLevel trafficLevel, int delayMinutes})>
  _getGoogleTrafficDuration({
    required LatLng start,
    required LatLng destination,
  }) async {
    final uri = Uri.https(
      'maps.googleapis.com',
      '/maps/api/directions/json',
      <String, String>{
        'origin': '${start.latitude},${start.longitude}',
        'destination': '${destination.latitude},${destination.longitude}',
        'mode': 'driving',
        'departure_time': 'now',
        'traffic_model': 'best_guess',
        'region': 'bd',
        'key': AppConfig.googleMapsApiKey,
      },
    );
    final response = await _client
        .get(uri, headers: {'User-Agent': _userAgent})
        .timeout(const Duration(seconds: 8));
    if (response.statusCode != 200) {
      throw HttpException('Google Directions returned ${response.statusCode}.');
    }
    final data = jsonDecode(response.body);
    if (data is! Map<String, dynamic> || data['status'] != 'OK') {
      throw const FormatException('Google Directions returned no duration.');
    }
    final routes = data['routes'];
    final legs = routes is List &&
            routes.isNotEmpty &&
            routes.first is Map<String, dynamic>
        ? (routes.first as Map<String, dynamic>)['legs']
        : null;
    final firstLeg = legs is List &&
            legs.isNotEmpty &&
            legs.first is Map<String, dynamic>
        ? legs.first as Map<String, dynamic>
        : null;
    final duration = firstLeg?['duration'];
    final normalSeconds = duration is Map<String, dynamic>
        ? (duration['value'] as num?)?.toDouble()
        : null;
    final trafficDuration = firstLeg?['duration_in_traffic'];
    final trafficSeconds = trafficDuration is Map<String, dynamic>
        ? (trafficDuration['value'] as num?)?.toDouble()
        : null;
    final effectiveSeconds = trafficSeconds ?? normalSeconds;
    if (effectiveSeconds == null) {
      throw const FormatException('Google Directions returned no duration.');
    }

    var trafficLevel = TrafficLevel.unknown;
    var delayMinutes = 0;
    if (normalSeconds != null && trafficSeconds != null) {
      final classified = classifyTraffic(
        normalSeconds: normalSeconds,
        trafficSeconds: trafficSeconds,
      );
      trafficLevel = classified.level;
      delayMinutes = classified.delayMinutes;
    }

    return (
      durationMinutes: (effectiveSeconds / 60).ceil(),
      trafficLevel: trafficLevel,
      delayMinutes: delayMinutes,
    );
  }

  void dispose() {
    if (_ownsClient) {
      _client.close();
    }
  }
}

class HttpException implements Exception {
  const HttpException(this.message);

  final String message;

  @override
  String toString() => message;
}
