import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import 'api_client.dart';

class DirectionsService {
  static const String _baseUrl = "https://zaqencare-api.azurewebsites.net/api/directions";

  Future<DirectionsResult?> getDirections({
    required LatLng origin,
    required LatLng destination,
  }) async {
    try {
      print("=== ROUTES REQUEST ===");
      print("Origin: ${origin.latitude},${origin.longitude}");
      print("Destination: ${destination.latitude},${destination.longitude}");
      print("URL: $_baseUrl");

      debugPrint('🗺️ Fetching directions from backend...');
      final response = await ApiClient.authorizedPost(
        _baseUrl,
        {
          'origin': {
            'lat': origin.latitude,
            'lng': origin.longitude,
          },
          'destination': {
            'lat': destination.latitude,
            'lng': destination.longitude,
          },
        },
      ).timeout(const Duration(seconds: 10));

      print("=== ROUTES RESPONSE ===");
      print(response.body);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        return DirectionsResult(
          polylineEncoded: data['polyline'],
          distance: data['distance'],
          duration: data['duration'],
        );
      } else {
        debugPrint(
            '⚠️ Directions API Error: ${response.statusCode} ${response.body}');
        return null;
      }
    } catch (e, stackTrace) {
      print("=== ROUTES ERROR ===");
      print(e);
      print(stackTrace);
      debugPrint('❌ Network Error (Directions): $e');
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
