import 'package:dio/dio.dart';
import 'dart:async';

class PlaceSearchService {
  final Dio _dio = Dio();
  final String _backendUrl;
  Timer? _debounceTimer;

  PlaceSearchService({
    String backendUrl =
        'https://convoy-route-risk-analyzer-nr0xfmztj.vercel.app',
  }) : _backendUrl = backendUrl;

  /// Search for places via backend geocoding proxy
  Future<List<PlaceResult>> searchPlaces(String query) async {
    if (query.trim().length < 2) return [];

    try {
      final response = await _dio.get(
        '$_backendUrl/geocode/search',
        queryParameters: {'q': query, 'limit': 5},
      );
      final places = response.data['places'] as List;
      return places.map((p) => PlaceResult.fromJson(p)).toList();
    } catch (e) {
      return [];
    }
  }

  /// Reverse geocode - get place name from coordinates
  Future<String> reverseGeocode(double lat, double lon) async {
    try {
      final response = await _dio.get(
        '$_backendUrl/geocode/reverse',
        queryParameters: {'lat': lat, 'lon': lon},
      );
      return response.data['name'] ?? '$lat, $lon';
    } catch (e) {
      return '$lat, $lon';
    }
  }

  /// Debounced search - useful for text field input
  void debouncedSearch(
    String query,
    void Function(List<PlaceResult>) onResults, {
    Duration delay = const Duration(milliseconds: 500),
  }) {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(delay, () async {
      final results = await searchPlaces(query);
      onResults(results);
    });
  }

  void dispose() {
    _debounceTimer?.cancel();
  }
}

class PlaceResult {
  final String name;
  final double lat;
  final double lon;
  final String type;
  final double importance;

  PlaceResult({
    required this.name,
    required this.lat,
    required this.lon,
    this.type = '',
    this.importance = 0,
  });

  factory PlaceResult.fromJson(Map<String, dynamic> json) {
    return PlaceResult(
      name: json['name'] ?? '',
      lat: (json['lat'] as num).toDouble(),
      lon: (json['lon'] as num).toDouble(),
      type: json['type'] ?? '',
      importance: (json['importance'] as num?)?.toDouble() ?? 0,
    );
  }

  /// Short display name (first part before comma)
  String get shortName {
    final parts = name.split(',');
    if (parts.length >= 2) {
      return '${parts[0].trim()}, ${parts[1].trim()}';
    }
    return name;
  }
}
