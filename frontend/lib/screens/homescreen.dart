import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:dio/dio.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:google_fonts/google_fonts.dart';

import 'dart:convert';
import 'dart:async';
import '../services/place_search_service.dart';
import '../services/auth_service.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with TickerProviderStateMixin {
  final MapController _mapController = MapController();
  final Dio _dio = Dio();
  final PlaceSearchService _placeSearch = PlaceSearchService();

  // Input controllers
  final TextEditingController _startController = TextEditingController();
  final TextEditingController _endController = TextEditingController();
  final TextEditingController _searchController = TextEditingController();

  // State
  bool _loading = false;
  bool _useUavData = false;
  bool _fetchAllRoutes = false;
  String? _error;
  List<dynamic> _routes = [];
  String? _liveUpdate;
  int _selectedRouteIndex = 0;

  // Map interaction mode
  _InputMode _inputMode = _InputMode.none;
  LatLng? _originPoint;
  LatLng? _destinationPoint;
  List<LatLng> _waypoints = [];
  String? _originName;
  String? _destinationName;
  List<String> _waypointNames = [];

  // Place search
  List<PlaceResult> _searchResults = [];
  bool _showSearchPanel = false;
  _SearchTarget? _searchTarget;

  // WebSocket
  late WebSocketChannel _channel;

  // Convoy composition
  final Map<String, int> _convoyComposition = {
    'motorcycle': 0,
    'truck': 1,
    'APC': 0,
    'tank': 0,
    'artillery': 0,
  };

  final Map<String, double> _vehicleRiskWeight = {
    'motorcycle': 0.1,
    'truck': 0.3,
    'APC': 0.5,
    'tank': 0.8,
    'artillery': 0.9,
  };

  final Map<String, IconData> _vehicleIcons = {
    'motorcycle': Icons.two_wheeler,
    'truck': Icons.local_shipping,
    'APC': Icons.shield,
    'tank': Icons.track_changes,
    'artillery': Icons.gps_fixed,
  };

  double get _convoyRiskMultiplier {
    double total = 0;
    int count = 0;
    _convoyComposition.forEach((type, qty) {
      if (qty > 0) {
        total += (_vehicleRiskWeight[type] ?? 0.3) * qty;
        count += qty;
      }
    });
    if (count == 0) return 1.0;
    double avgWeight = total / count;
    double sizeFactor = 1.0 + (count / 20).clamp(0.0, 0.5);
    return (avgWeight * sizeFactor).clamp(0.5, 2.0);
  }

  int get _totalVehicles =>
      _convoyComposition.values.fold(0, (a, b) => a + b);

  @override
  void initState() {
    super.initState();
    _connectWebSocket();
  }

  void _connectWebSocket() {
    try {
      _channel = WebSocketChannel.connect(
        Uri.parse('ws://localhost:8000/ws/risk-updates'),
      );
      _channel.stream.listen(
        (message) {
          final data = jsonDecode(message);
          if (data['type'] == 'route_computed') {
            setState(() {
              _liveUpdate =
                  'Route ${data['route_id'] + 1} · Safety: ${data['safety']} · ${data['distance_km']} km';
            });
            Future.delayed(const Duration(seconds: 4), () {
              if (mounted) setState(() => _liveUpdate = null);
            });
          }
        },
        onError: (e) => debugPrint('WebSocket error: $e'),
        onDone: () => debugPrint('WebSocket closed'),
      );
    } catch (e) {
      debugPrint('WebSocket connection failed: $e');
    }
  }

  @override
  void dispose() {
    _channel.sink.close();
    _startController.dispose();
    _endController.dispose();
    _searchController.dispose();
    _placeSearch.dispose();
    super.dispose();
  }

  // ─── Map Tap Handler ──────────────────────────────────────────
  void _onMapTap(TapPosition tapPosition, LatLng point) {
    if (_inputMode == _InputMode.none) return;

    setState(() {
      switch (_inputMode) {
        case _InputMode.origin:
          _originPoint = point;
          _startController.text = '${point.latitude.toStringAsFixed(4)}, ${point.longitude.toStringAsFixed(4)}';
          _originName = null;
          // Auto-switch to destination
          _inputMode = _InputMode.destination;
          break;
        case _InputMode.destination:
          _destinationPoint = point;
          _endController.text = '${point.latitude.toStringAsFixed(4)}, ${point.longitude.toStringAsFixed(4)}';
          _destinationName = null;
          _inputMode = _InputMode.none;
          break;
        case _InputMode.waypoint:
          if (_waypoints.length < 5) {
            _waypoints.add(point);
            _waypointNames.add('Waypoint ${_waypoints.length}');
          }
          break;
        default:
          break;
      }
    });

    // Reverse geocode the tapped point
    _reverseGeocodeTappedPoint(point);
  }

  Future<void> _reverseGeocodeTappedPoint(LatLng point) async {
    final name = await _placeSearch.reverseGeocode(
      point.latitude,
      point.longitude,
    );
    if (!mounted) return;
    setState(() {
      if (_originPoint == point) {
        _originName = name;
      } else if (_destinationPoint == point) {
        _destinationName = name;
      }
    });
  }

  // ─── Place Search ─────────────────────────────────────────────
  void _onSearchChanged(String query) {
    _placeSearch.debouncedSearch(query, (results) {
      if (mounted) setState(() => _searchResults = results);
    });
  }

  void _selectPlace(PlaceResult place) {
    final point = LatLng(place.lat, place.lon);
    setState(() {
      _searchResults = [];
      _searchController.clear();

      switch (_searchTarget) {
        case _SearchTarget.origin:
          _originPoint = point;
          _originName = place.shortName;
          _startController.text = '${place.lat.toStringAsFixed(4)}, ${place.lon.toStringAsFixed(4)}';
          break;
        case _SearchTarget.destination:
          _destinationPoint = point;
          _destinationName = place.shortName;
          _endController.text = '${place.lat.toStringAsFixed(4)}, ${place.lon.toStringAsFixed(4)}';
          break;
        case _SearchTarget.waypoint:
          if (_waypoints.length < 5) {
            _waypoints.add(point);
            _waypointNames.add(place.shortName);
          }
          break;
        default:
          break;
      }
      _showSearchPanel = false;
    });

    _mapController.move(point, 10);
  }

  // ─── Route Analysis ───────────────────────────────────────────
  Future<void> _analyzeRoute() async {
    // Parse from text fields if points not set via tap/search
    if (_originPoint == null) {
      final parts = _startController.text.trim().split(',');
      if (parts.length == 2) {
        try {
          _originPoint = LatLng(
            double.parse(parts[0].trim()),
            double.parse(parts[1].trim()),
          );
        } catch (_) {}
      }
    }
    if (_destinationPoint == null) {
      final parts = _endController.text.trim().split(',');
      if (parts.length == 2) {
        try {
          _destinationPoint = LatLng(
            double.parse(parts[0].trim()),
            double.parse(parts[1].trim()),
          );
        } catch (_) {}
      }
    }

    if (_originPoint == null || _destinationPoint == null) {
      setState(() => _error = 'Set both origin and destination');
      return;
    }

    if (_totalVehicles == 0) {
      setState(() => _error = 'Add at least one vehicle to the convoy');
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
      _routes = [];
      _liveUpdate = null;
      _selectedRouteIndex = 0;
    });

    try {
      final dominantVehicle = _convoyComposition.entries
          .reduce((a, b) => a.value >= b.value ? a : b)
          .key;

      final waypointsList = _waypoints
          .map((wp) => [wp.latitude, wp.longitude])
          .toList();

      final response = await _dio.post(
        'http://localhost:8000/route/plan',
        data: {
          "origin": [_originPoint!.latitude, _originPoint!.longitude],
          "destination": [_destinationPoint!.latitude, _destinationPoint!.longitude],
          "waypoints": waypointsList.isNotEmpty ? waypointsList : null,
          "k": 3,
          "vehicle_type": dominantVehicle,
          "convoy_composition": _convoyComposition,
          "risk_multiplier": _convoyRiskMultiplier,
          "origin_name": _originName,
          "destination_name": _destinationName,
          "use_uav_data": _useUavData,
          "fetch_all_routes": _fetchAllRoutes,
        },
      );

      final routes = response.data['routes'] as List;

      // Apply convoy risk multiplier
      for (var route in routes) {
        final original = (route['safety_probability'] as num).toDouble();
        final adjusted = (original / _convoyRiskMultiplier).clamp(0.0, 1.0);
        route['safety_probability'] = adjusted;
        route['safety_percentage'] = '${(adjusted * 100).toStringAsFixed(2)}%';
      }

      routes.sort(
        (a, b) => (b['safety_probability'] as num).compareTo(
          a['safety_probability'] as num,
        ),
      );

      setState(() => _routes = routes);

      // Center map on route
      if (routes.isNotEmpty) {
        final firstPath = routes[0]['path'] as List;
        final points = firstPath
            .map<LatLng>((p) => LatLng(
                  (p[0] as num).toDouble(),
                  (p[1] as num).toDouble(),
                ))
            .toList();
        if (points.isNotEmpty) {
          _mapController.move(points[points.length ~/ 2], 6);
        }
      }
    } catch (e) {
      setState(() => _error = 'Failed to connect to backend: $e');
    } finally {
      setState(() => _loading = false);
    }
  }

  // ─── Polyline Builder ─────────────────────────────────────────
  List<Polyline> _buildPolylines() {
    List<Polyline> polylines = [];
    final routeColors = [
      const Color(0xFF10b981),
      const Color(0xFFf59e0b),
      const Color(0xFFef4444),
      const Color(0xFF8b5cf6),
      const Color(0xFF3b82f6),
    ];

    for (int i = 0; i < _routes.length; i++) {
      final segments = _routes[i]['segments'] as List?;
      if (segments == null || segments.isEmpty) continue;

      List<LatLng> currentPoints = [];
      Color? currentColor;

      for (final segment in segments) {
        final risk = (segment['risk'] as num).toDouble();
        final start = segment['start'] as List;
        final end = segment['end'] as List;

        Color color;
        if (i == _selectedRouteIndex) {
          color = risk < 0.2
              ? const Color(0xFF10b981)
              : risk < 0.5
                  ? const Color(0xFFf59e0b)
                  : const Color(0xFFef4444);
        } else {
          color = routeColors[i % routeColors.length].withValues(alpha: 0.25);
        }

        if (currentColor == null || color != currentColor) {
          if (currentPoints.length >= 2) {
            polylines.add(Polyline(
              points: currentPoints,
              strokeWidth: i == _selectedRouteIndex ? 5.0 : 2.5,
              color: currentColor!,
            ));
          }
          currentColor = color;
          currentPoints = [
            LatLng(
              (start[0] as num).toDouble(),
              (start[1] as num).toDouble(),
            )
          ];
        }
        currentPoints.add(LatLng(
          (end[0] as num).toDouble(),
          (end[1] as num).toDouble(),
        ));
      }
      if (currentPoints.length >= 2) {
        polylines.add(Polyline(
          points: currentPoints,
          strokeWidth: i == _selectedRouteIndex ? 5.0 : 2.5,
          color: currentColor!,
        ));
      }

      // Draw local detours for the selected route
      if (i == _selectedRouteIndex) {
        final detours = _routes[i]['local_detours'] as List?;
        if (detours != null) {
          for (final detour in detours) {
            final path = detour['path'] as List?;
            final dRisk = (detour['detour_avg_risk'] as num).toDouble();
            if (path == null || path.isEmpty) continue;

            List<LatLng> detourPoints = path.map((p) {
              return LatLng((p[0] as num).toDouble(), (p[1] as num).toDouble());
            }).toList();

            Color detourColor = dRisk < 0.2
                ? const Color(0xFF10b981)
                : dRisk < 0.5
                    ? const Color(0xFFf59e0b)
                    : const Color(0xFFef4444);

            polylines.add(Polyline(
              points: detourPoints,
              strokeWidth: 4.0,
              color: detourColor,
              pattern: StrokePattern.dashed(segments: const [8, 8]),
            ));
          }
        }
      }
    }
    return polylines;
  }

  // ─── Marker Builder ───────────────────────────────────────────
  List<Marker> _buildMarkers() {
    List<Marker> markers = [];

    if (_originPoint != null) {
      markers.add(Marker(
        point: _originPoint!,
        width: 44,
        height: 44,
        child: _buildMarkerIcon(
          Icons.play_circle_filled,
          const Color(0xFF10b981),
          'A',
        ),
      ));
    }

    if (_destinationPoint != null) {
      markers.add(Marker(
        point: _destinationPoint!,
        width: 44,
        height: 44,
        child: _buildMarkerIcon(
          Icons.flag_circle,
          const Color(0xFFef4444),
          'B',
        ),
      ));
    }

    for (int i = 0; i < _waypoints.length; i++) {
      markers.add(Marker(
        point: _waypoints[i],
        width: 36,
        height: 36,
        child: _buildMarkerIcon(
          Icons.circle,
          const Color(0xFFf59e0b),
          '${i + 1}',
        ),
      ));
    }

    return markers;
  }

  Widget _buildMarkerIcon(IconData icon, Color color, String label) {
    return Container(
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 2),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.5),
            blurRadius: 8,
          ),
        ],
      ),
      child: Center(
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: 14,
          ),
        ),
      ),
    );
  }

  // ─── Clear All ────────────────────────────────────────────────
  void _clearAll() {
    setState(() {
      _originPoint = null;
      _destinationPoint = null;
      _waypoints = [];
      _waypointNames = [];
      _originName = null;
      _destinationName = null;
      _startController.clear();
      _endController.clear();
      _routes = [];
      _error = null;
      _inputMode = _InputMode.none;
      _selectedRouteIndex = 0;
    });
  }

  // ─── UI BUILD ─────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('CONVOY RISK ANALYZER'),
        actions: [
          if (_inputMode != _InputMode.none)
            Container(
              margin: const EdgeInsets.only(right: 8),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFF10b981).withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: const Color(0xFF10b981).withValues(alpha: 0.5),
                ),
              ),
              child: Text(
                'TAP MAP: ${_inputMode.name.toUpperCase()}',
                style: GoogleFonts.rajdhani(
                  color: const Color(0xFF10b981),
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                  letterSpacing: 1,
                ),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.logout, size: 20),
            tooltip: 'Sign Out',
            onPressed: () => AuthService.signOut(),
          ),
        ],
      ),
      body: Stack(
        children: [
          // ── Map ──────────────────────────────────────────────
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: const LatLng(20.5937, 78.9629),
              initialZoom: 5,
              onTap: _onMapTap,
            ),
            children: [
              TileLayer(
                urlTemplate:
                    'https://tiles.stadiamaps.com/tiles/alidade_smooth_dark/{z}/{x}/{y}{r}.png?api_key=9070a58a-cace-4eca-94ed-779f824a17ce',
                userAgentPackageName: 'com.convoy.risk',
                retinaMode: true,
              ),
              if (_routes.isNotEmpty)
                PolylineLayer(polylines: _buildPolylines()),
              MarkerLayer(markers: _buildMarkers()),
            ],
          ),

          // ── Live Update Banner ───────────────────────────────
          if (_liveUpdate != null)
            Positioned(
              top: 12,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1e293b).withValues(alpha: 0.95),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                      color: const Color(0xFF10b981).withValues(alpha: 0.5),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF10b981).withValues(alpha: 0.2),
                        blurRadius: 12,
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.radar,
                          color: Color(0xFF10b981), size: 16),
                      const SizedBox(width: 8),
                      Text(
                        _liveUpdate!,
                        style: GoogleFonts.sourceCodePro(
                          color: Colors.white,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // ── Left Control Panel ───────────────────────────────
          Positioned(
            top: 12,
            left: 12,
            width: 340,
            bottom: 12,
            child: _buildControlPanel(),
          ),

          // ── Right Route Results Panel ────────────────────────
          if (_routes.isNotEmpty)
            Positioned(
              top: 12,
              right: 12,
              width: 320,
              bottom: 12,
              child: _buildRouteResultsPanel(),
            ),

          // ── Search Overlay ───────────────────────────────────
          if (_showSearchPanel) _buildSearchOverlay(),
        ],
      ),
    );
  }

  // ─── Control Panel ────────────────────────────────────────────
  Widget _buildControlPanel() {
    return Card(
      elevation: 12,
      color: const Color(0xFF1e293b).withValues(alpha: 0.95),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: const Color(0xFF10b981).withValues(alpha: 0.15),
        ),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Mode Selector Buttons
            _buildSectionLabel('INPUT MODE'),
            const SizedBox(height: 8),
            Row(
              children: [
                _buildModeButton(
                  'ORIGIN',
                  Icons.my_location,
                  _inputMode == _InputMode.origin,
                  () => setState(() => _inputMode = _InputMode.origin),
                ),
                const SizedBox(width: 6),
                _buildModeButton(
                  'DEST',
                  Icons.flag,
                  _inputMode == _InputMode.destination,
                  () => setState(() => _inputMode = _InputMode.destination),
                ),
                const SizedBox(width: 6),
                _buildModeButton(
                  'WAYPOINT',
                  Icons.add_location_alt,
                  _inputMode == _InputMode.waypoint,
                  () => setState(() => _inputMode = _InputMode.waypoint),
                ),
              ],
            ),
            const SizedBox(height: 14),

            // Origin Field
            _buildLocationInput(
              controller: _startController,
              label: 'ORIGIN',
              name: _originName,
              icon: Icons.play_circle_filled,
              color: const Color(0xFF10b981),
              onSearch: () {
                setState(() {
                  _showSearchPanel = true;
                  _searchTarget = _SearchTarget.origin;
                });
              },
              onClear: () => setState(() {
                _originPoint = null;
                _originName = null;
                _startController.clear();
                _routes.clear();
              }),
            ),
            const SizedBox(height: 10),

            // Waypoints
            if (_waypoints.isNotEmpty) ...[
              ..._waypoints.asMap().entries.map((entry) => Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: const Color(0xFFf59e0b).withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color:
                              const Color(0xFFf59e0b).withValues(alpha: 0.3),
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 22,
                            height: 22,
                            decoration: const BoxDecoration(
                              color: Color(0xFFf59e0b),
                              shape: BoxShape.circle,
                            ),
                            child: Center(
                              child: Text(
                                '${entry.key + 1}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _waypointNames.length > entry.key
                                  ? _waypointNames[entry.key]
                                  : '${entry.value.latitude.toStringAsFixed(4)}, ${entry.value.longitude.toStringAsFixed(4)}',
                              style: const TextStyle(
                                  fontSize: 11, color: Colors.white70),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          InkWell(
                            onTap: () => setState(() {
                              _waypoints.removeAt(entry.key);
                              if (_waypointNames.length > entry.key) {
                                _waypointNames.removeAt(entry.key);
                              }
                              _routes.clear();
                            }),
                            child: const Icon(Icons.close,
                                size: 16, color: Colors.grey),
                          ),
                        ],
                      ),
                    ),
                  )),
              if (_waypoints.length < 5)
                TextButton.icon(
                  onPressed: () {
                    setState(() {
                      _showSearchPanel = true;
                      _searchTarget = _SearchTarget.waypoint;
                    });
                  },
                  icon: const Icon(Icons.add, size: 14),
                  label: Text(
                    'ADD WAYPOINT VIA SEARCH',
                    style: GoogleFonts.rajdhani(fontSize: 11, letterSpacing: 1),
                  ),
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFFf59e0b),
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 30),
                  ),
                ),
              const SizedBox(height: 6),
            ],

            // Destination Field
            _buildLocationInput(
              controller: _endController,
              label: 'DESTINATION',
              name: _destinationName,
              icon: Icons.flag_circle,
              color: const Color(0xFFef4444),
              onSearch: () {
                setState(() {
                  _showSearchPanel = true;
                  _searchTarget = _SearchTarget.destination;
                });
              },
              onClear: () => setState(() {
                _destinationPoint = null;
                _destinationName = null;
                _endController.clear();
                _routes.clear();
              }),
            ),
            const SizedBox(height: 14),

            // Convoy Composition
            _buildSectionLabel('CONVOY COMPOSITION'),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFF0f172a).withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: const Color(0xFF334155).withValues(alpha: 0.5),
                ),
              ),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '$_totalVehicles vehicles',
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.grey[400],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: _convoyRiskMultiplier > 1.2
                              ? const Color(0xFFef4444).withValues(alpha: 0.15)
                              : const Color(0xFF10b981).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          'RISK x${_convoyRiskMultiplier.toStringAsFixed(2)}',
                          style: GoogleFonts.rajdhani(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: _convoyRiskMultiplier > 1.2
                                ? const Color(0xFFef4444)
                                : const Color(0xFF10b981),
                            letterSpacing: 1,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ..._convoyComposition.entries.map((e) => _buildVehicleRow(
                        e.key,
                        e.key[0].toUpperCase() + e.key.substring(1),
                      )),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // UAV Switch
            Container(
              decoration: BoxDecoration(
                color: _useUavData ? const Color(0xFF0ea5e9).withValues(alpha: 0.1) : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _useUavData ? const Color(0xFF0ea5e9).withValues(alpha: 0.3) : Colors.transparent,
                ),
              ),
              child: SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                title: Text(
                  'UAV OVERWATCH (DRONE DATALINK)',
                  style: GoogleFonts.rajdhani(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: _useUavData ? const Color(0xFF0ea5e9) : Colors.grey[400],
                    letterSpacing: 1,
                  ),
                ),
                subtitle: Text(
                  'Reduces fog-of-war risk, with probability to spot active hostiles.',
                  style: TextStyle(
                    fontSize: 10,
                    color: Colors.grey[500],
                  ),
                ),
                value: _useUavData,
                activeThumbColor: const Color(0xFF0ea5e9),
                onChanged: (val) => setState(() => _useUavData = val),
              ),
            ),
            const SizedBox(height: 14),

            // All Routes Switch
            Container(
              decoration: BoxDecoration(
                color: _fetchAllRoutes ? const Color(0xFFa855f7).withValues(alpha: 0.1) : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _fetchAllRoutes ? const Color(0xFFa855f7).withValues(alpha: 0.3) : Colors.transparent,
                ),
              ),
              child: SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                title: Text(
                  'ALL POSSIBLE ROUTES',
                  style: GoogleFonts.rajdhani(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: _fetchAllRoutes ? const Color(0xFFa855f7) : Colors.grey[400],
                    letterSpacing: 1,
                  ),
                ),
                subtitle: Text(
                  'Generates extended map permutations for detailed comparison.',
                  style: TextStyle(
                    fontSize: 10,
                    color: Colors.grey[500],
                  ),
                ),
                value: _fetchAllRoutes,
                activeThumbColor: const Color(0xFFa855f7),
                onChanged: (val) => setState(() => _fetchAllRoutes = val),
              ),
            ),
            const SizedBox(height: 14),

            // Action Buttons
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _loading ? null : _analyzeRoute,
                    icon: _loading
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.radar, size: 18),
                    label: Text(
                      _loading ? 'ANALYZING...' : 'ANALYZE',
                      style: GoogleFonts.rajdhani(
                        fontWeight: FontWeight.w700,
                        letterSpacing: 2,
                        fontSize: 14,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      backgroundColor: const Color(0xFF10b981),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  onPressed: _clearAll,
                  icon: const Icon(Icons.clear_all),
                  tooltip: 'Clear All',
                  style: IconButton.styleFrom(
                    backgroundColor: const Color(0xFF334155),
                    foregroundColor: Colors.white,
                  ),
                ),
              ],
            ),

            // Error
            if (_error != null) ...[
              const SizedBox(height: 10),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFFef4444).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: const Color(0xFFef4444).withValues(alpha: 0.3),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.error_outline,
                        color: Color(0xFFef4444), size: 16),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _error!,
                        style: const TextStyle(
                          color: Color(0xFFef4444),
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ─── Route Results Panel ──────────────────────────────────────
  Widget _buildRouteResultsPanel() {
    return Card(
      elevation: 12,
      color: const Color(0xFF1e293b).withValues(alpha: 0.95),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: const Color(0xFF10b981).withValues(alpha: 0.15),
        ),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildSectionLabel('ROUTE ANALYSIS RESULTS'),
            const SizedBox(height: 4),
            Text(
              '${_routes.length} routes found',
              style: TextStyle(fontSize: 11, color: Colors.grey[500]),
            ),
            const SizedBox(height: 12),

            // Route cards
            ..._routes.asMap().entries.map((entry) {
              final route = entry.value;
              final isSelected = entry.key == _selectedRouteIndex;
              final safety =
                  (route['safety_probability'] as num).toDouble();
              final breakdown = route['risk_breakdown'] as Map?;

              return GestureDetector(
                onTap: () =>
                    setState(() => _selectedRouteIndex = entry.key),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? const Color(0xFF10b981).withValues(alpha: 0.1)
                        : const Color(0xFF0f172a).withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: isSelected
                          ? const Color(0xFF10b981).withValues(alpha: 0.5)
                          : const Color(0xFF334155).withValues(alpha: 0.3),
                      width: isSelected ? 1.5 : 1,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Route header
                      Row(
                        children: [
                          Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: _getRiskColor(safety),
                            ),
                            child: Center(
                              child: Text(
                                '${entry.key + 1}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment:
                                  CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Route ${entry.key + 1}',
                                  style: GoogleFonts.rajdhani(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15,
                                    color: Colors.white,
                                    letterSpacing: 1,
                                  ),
                                ),
                                Text(
                                  '${route['distance_km']} km · ${route['duration_hrs']} hrs',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Colors.grey[400],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          // Safety badge
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color:
                                  _getRiskColor(safety).withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: _getRiskColor(safety)
                                    .withValues(alpha: 0.4),
                              ),
                            ),
                            child: Text(
                              route['safety_percentage'],
                              style: GoogleFonts.sourceCodePro(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: _getRiskColor(safety),
                              ),
                            ),
                          ),
                        ],
                      ),

                      // Risk breakdown
                      if (breakdown != null) ...[
                        const SizedBox(height: 12),
                        const Divider(color: Color(0xFF334155), height: 1),
                        const SizedBox(height: 12),
                        _buildSectionLabel('RISK BREAKDOWN'),
                        const SizedBox(height: 8),
                        _buildRiskBar('Terrain',
                            breakdown['terrain'] as num? ?? 0, Colors.orange),
                        _buildRiskBar(
                            'Weather',
                            breakdown['weather'] as num? ?? 0,
                            const Color(0xFF3b82f6)),
                        _buildRiskBar(
                            'Traffic',
                            breakdown['traffic'] as num? ?? 0,
                            const Color(0xFF8b5cf6)),
                        _buildRiskBar(
                            'Time of Day',
                            breakdown['time_of_day'] as num? ?? 0,
                            const Color(0xFFf59e0b)),
                        _buildRiskBar(
                            'Historical Threat',
                            breakdown['historical_threat'] as num? ?? 0,
                            const Color(0xFFef4444)),
                        if (_useUavData)
                          _buildRiskBar(
                              'UAV Intel',
                              (breakdown['uav_intel'] as num? ?? 0).abs(),
                              const Color(0xFF0ea5e9),
                              prefix: (breakdown['uav_intel'] as num? ?? 0) < 0 ? '-' : '+'),

                        if (isSelected) ...[
                          // Weather info
                          if (route['weather_info'] != null) ...[
                            const SizedBox(height: 12),
                            const Divider(
                                color: Color(0xFF334155), height: 1),
                            const SizedBox(height: 10),
                            _buildWeatherInfo(route['weather_info']),
                          ],

                          // Traffic info
                          if (route['traffic_info'] != null) ...[
                            const SizedBox(height: 8),
                            _buildTrafficInfo(route['traffic_info']),
                          ],
                        ],
                      ],
                    ],
                  ),
                ),
              );
            }),

            // Time of day info
            if (_routes.isNotEmpty && _routes[0]['time_of_day'] != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF0f172a).withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: const Color(0xFF334155).withValues(alpha: 0.3),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.schedule,
                        color: Color(0xFFf59e0b), size: 16),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _routes[0]['time_of_day']['description'] ?? '',
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.grey[400],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ─── Search Overlay ───────────────────────────────────────────
  Widget _buildSearchOverlay() {
    return Positioned.fill(
      child: GestureDetector(
        onTap: () => setState(() => _showSearchPanel = false),
        child: Container(
          color: Colors.black54,
          child: Center(
            child: GestureDetector(
              onTap: () {}, // absorb tap
              child: Container(
                width: 420,
                constraints: const BoxConstraints(maxHeight: 500),
                decoration: BoxDecoration(
                  color: const Color(0xFF1e293b),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: const Color(0xFF10b981).withValues(alpha: 0.3),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.5),
                      blurRadius: 24,
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Search header
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: const BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: Color(0xFF334155),
                          ),
                        ),
                      ),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.search,
                                  color: Color(0xFF10b981), size: 20),
                              const SizedBox(width: 8),
                              Text(
                                'SEARCH ${_searchTarget?.name.toUpperCase() ?? "LOCATION"}',
                                style: GoogleFonts.rajdhani(
                                  color: const Color(0xFF10b981),
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 2,
                                  fontSize: 14,
                                ),
                              ),
                              const Spacer(),
                              IconButton(
                                icon: const Icon(Icons.close,
                                    size: 18, color: Colors.grey),
                                onPressed: () =>
                                    setState(() => _showSearchPanel = false),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _searchController,
                            autofocus: true,
                            style: const TextStyle(color: Colors.white),
                            onChanged: _onSearchChanged,
                            decoration: InputDecoration(
                              hintText: 'Search for a place...',
                              hintStyle: TextStyle(color: Colors.grey[600]),
                              prefixIcon: const Icon(Icons.location_on,
                                  color: Colors.grey, size: 18),
                              filled: true,
                              fillColor: const Color(0xFF0f172a),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide.none,
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                  vertical: 12, horizontal: 12),
                            ),
                          ),
                        ],
                      ),
                    ),

                    // Results
                    if (_searchResults.isNotEmpty)
                      Flexible(
                        child: ListView.builder(
                          shrinkWrap: true,
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          itemCount: _searchResults.length,
                          itemBuilder: (context, index) {
                            final place = _searchResults[index];
                            return ListTile(
                              dense: true,
                              leading: const Icon(Icons.place,
                                  color: Color(0xFF10b981), size: 20),
                              title: Text(
                                place.shortName,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                ),
                              ),
                              subtitle: Text(
                                place.name,
                                style: TextStyle(
                                  color: Colors.grey[500],
                                  fontSize: 11,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: () => _selectPlace(place),
                            );
                          },
                        ),
                      )
                    else if (_searchController.text.length >= 2)
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'Searching...',
                          style: TextStyle(
                            color: Colors.grey[500],
                            fontSize: 12,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ─── Helper Widgets ───────────────────────────────────────────
  Widget _buildSectionLabel(String text) {
    return Text(
      text,
      style: GoogleFonts.rajdhani(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        color: Colors.grey[500],
        letterSpacing: 2,
      ),
    );
  }

  Widget _buildModeButton(
      String label, IconData icon, bool isActive, VoidCallback onTap) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: isActive
                ? const Color(0xFF10b981).withValues(alpha: 0.2)
                : const Color(0xFF0f172a).withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isActive
                  ? const Color(0xFF10b981)
                  : const Color(0xFF334155),
            ),
          ),
          child: Column(
            children: [
              Icon(
                icon,
                size: 16,
                color: isActive
                    ? const Color(0xFF10b981)
                    : Colors.grey[500],
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: GoogleFonts.rajdhani(
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  color: isActive
                      ? const Color(0xFF10b981)
                      : Colors.grey[500],
                  letterSpacing: 1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLocationInput({
    required TextEditingController controller,
    required String label,
    required String? name,
    required IconData icon,
    required Color color,
    required VoidCallback onSearch,
    required VoidCallback onClear,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (name != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              name,
              style: TextStyle(fontSize: 11, color: color),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                style: GoogleFonts.sourceCodePro(
                  color: Colors.white,
                  fontSize: 12,
                ),
                decoration: InputDecoration(
                  labelText: label,
                  labelStyle: GoogleFonts.rajdhani(
                    color: color,
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                    letterSpacing: 1.5,
                  ),
                  hintText: 'lat, lon',
                  hintStyle: TextStyle(color: Colors.grey[700], fontSize: 12),
                  prefixIcon: Icon(icon, color: color, size: 18),
                  filled: true,
                  fillColor: const Color(0xFF0f172a).withValues(alpha: 0.6),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: color.withValues(alpha: 0.3)),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: color.withValues(alpha: 0.3)),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: color),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                      vertical: 10, horizontal: 8),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 4),
            IconButton(
              icon: const Icon(Icons.search, size: 18),
              onPressed: onSearch,
              tooltip: 'Search place',
              style: IconButton.styleFrom(
                backgroundColor: color.withValues(alpha: 0.15),
                foregroundColor: color,
                minimumSize: const Size(36, 36),
              ),
            ),
            if (controller.text.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.close, size: 16),
                onPressed: onClear,
                style: IconButton.styleFrom(
                  foregroundColor: Colors.grey,
                  minimumSize: const Size(28, 28),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildVehicleRow(String type, String label) {
    final count = _convoyComposition[type] ?? 0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Icon(
            _vehicleIcons[type] ?? Icons.directions_car,
            size: 16,
            color: Colors.grey[400],
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: TextStyle(fontSize: 12, color: Colors.grey[300]),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.remove_circle_outline, size: 18),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
            color: Colors.grey[500],
            onPressed:
                count > 0 ? () => setState(() => _convoyComposition[type] = count - 1) : null,
          ),
          SizedBox(
            width: 28,
            child: Text(
              '$count',
              textAlign: TextAlign.center,
              style: GoogleFonts.sourceCodePro(
                fontWeight: FontWeight.bold,
                fontSize: 13,
                color: count > 0 ? Colors.white : Colors.grey[600],
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.add_circle_outline, size: 18),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
            color: const Color(0xFF10b981),
            onPressed: () =>
                setState(() => _convoyComposition[type] = count + 1),
          ),
        ],
      ),
    );
  }

  Widget _buildRiskBar(String label, num value, Color color, {String? prefix}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          SizedBox(
            width: 75,
            child: Text(
              label,
              style: TextStyle(fontSize: 11, color: Colors.grey[400]),
            ),
          ),
          Expanded(
            child: Stack(
              children: [
                Container(
                  height: 6,
                  decoration: BoxDecoration(
                    color: const Color(0xFF0f172a),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                FractionallySizedBox(
                  widthFactor: value.toDouble().clamp(0.0, 1.0),
                  child: Container(
                    height: 6,
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 36,
            child: Text(
              '${prefix ?? ''}${(value.toDouble() * 100).toStringAsFixed(0)}%',
              textAlign: TextAlign.right,
              style: GoogleFonts.sourceCodePro(
                fontSize: 10,
                color: Colors.grey[400],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWeatherInfo(Map<String, dynamic> weatherInfo) {
    final origin = weatherInfo['origin'] as Map?;
    if (origin == null) {
      return const SizedBox.shrink();
    }

    final condition = origin['weather_main'] ?? 'Unknown';
    final temp = origin['temperature'];

    return Row(
      children: [
        Icon(
          _getWeatherIcon(condition),
          color: const Color(0xFF3b82f6),
          size: 16,
        ),
        const SizedBox(width: 6),
        Text(
          condition,
          style: const TextStyle(fontSize: 11, color: Colors.white70),
        ),
        if (temp != null) ...[
          const SizedBox(width: 6),
          Text(
            '${(temp as num).toStringAsFixed(0)}°C',
            style: TextStyle(fontSize: 11, color: Colors.grey[400]),
          ),
        ],
      ],
    );
  }

  Widget _buildTrafficInfo(Map<String, dynamic> trafficInfo) {
    final avgSpeed = trafficInfo['avg_speed_kmh'];
    final slowSegs = trafficInfo['slow_segments'] ?? 0;

    return Row(
      children: [
        const Icon(Icons.traffic, color: Color(0xFF8b5cf6), size: 16),
        const SizedBox(width: 6),
        if (avgSpeed != null)
          Text(
            '${(avgSpeed as num).toStringAsFixed(0)} km/h avg',
            style: const TextStyle(fontSize: 11, color: Colors.white70),
          ),
        if (slowSegs > 0) ...[
          const SizedBox(width: 8),
          Text(
            '$slowSegs slow segments',
            style: TextStyle(fontSize: 11, color: Colors.grey[400]),
          ),
        ],
      ],
    );
  }

  Color _getRiskColor(double safety) {
    if (safety >= 0.7) return const Color(0xFF10b981);
    if (safety >= 0.4) return const Color(0xFFf59e0b);
    return const Color(0xFFef4444);
  }

  IconData _getWeatherIcon(String condition) {
    switch (condition.toLowerCase()) {
      case 'clear':
        return Icons.wb_sunny;
      case 'clouds':
        return Icons.cloud;
      case 'rain':
      case 'drizzle':
        return Icons.water_drop;
      case 'thunderstorm':
        return Icons.flash_on;
      case 'snow':
        return Icons.ac_unit;
      case 'fog':
      case 'mist':
      case 'haze':
        return Icons.blur_on;
      default:
        return Icons.cloud;
    }
  }
}

// ─── Enums ────────────────────────────────────────────────────────
enum _InputMode { none, origin, destination, waypoint }

enum _SearchTarget { origin, destination, waypoint }
