import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;

class DirectionsService {
  static const String _apiKey = 'AIzaSyAr-FVIycKleOf_eQtSZdmnWAD9acufQAs';
  static const String _baseUrl =
      'https://maps.googleapis.com/maps/api/directions/json';

  Future<DirectionsResult?> getDirections({
    required LatLng origin,
    required LatLng destination,
  }) async {
    try {
      final uri = Uri.parse(_baseUrl).replace(queryParameters: {
        'origin':
            '${origin.latitude.toStringAsFixed(7)},${origin.longitude.toStringAsFixed(7)}',
        'destination':
            '${destination.latitude.toStringAsFixed(7)},${destination.longitude.toStringAsFixed(7)}',
        'mode': 'driving',
        'key': _apiKey,
      });

      debugPrint('🗺️ Fetching directions: $uri');

      final response = await http.get(uri).timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);

        if (data['status'] != 'OK') {
          debugPrint('⚠️ Directions API status: ${data['status']}');
          debugPrint(
              '⚠️ Directions error_message: ${data['error_message'] ?? 'none'}');
          return null;
        }

        final route = data['routes'][0];
        final leg = route['legs'][0];
        final polyline = route['overview_polyline']['points'];
        final distance = leg['distance']['text'];
        final duration = leg['duration']['text'];

        return DirectionsResult(
          polylineEncoded: polyline,
          distance: distance,
          duration: duration,
        );
      } else {
        debugPrint(
            '⚠️ Directions HTTP ${response.statusCode}: ${response.body}');
        return null;
      }
    } catch (e) {
      debugPrint('❌ Directions error: $e');
      return null;
    }
  }
}

class DirectionsResult {
  final String polylineEncoded;
  final String distance;
  final String duration;

  DirectionsResult({
    required this.polylineEncoded,
    required this.distance,
    required this.duration,
  });
}
