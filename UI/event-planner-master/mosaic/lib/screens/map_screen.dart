import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:google_fonts/google_fonts.dart';
import '../core/app_config.dart';
import '../models/chat_response.dart';
import '../theme/app_theme.dart';
import '../widgets/privacy_policy_link.dart' show openExternalUrl;

/// A stop that can be drawn on the map.
class MapStop {
  final String name;
  final LatLng point;
  final String? time;
  final String? stopType;
  const MapStop({required this.name, required this.point, this.time, this.stopType});
}

/// Map screen using flutter_map + OpenStreetMap tiles (free, no API key).
///
/// Shows numbered markers for the itinerary stops that have real
/// coordinates. Pass stops as maps with 'lat', 'lng', 'name' and optionally
/// 'time' / 'stop_type' (e.g. rows from `itinerary_stops`), or use
/// [MapScreen.fromItinerary].
class MapScreen extends StatelessWidget {
  final List<Map<String, dynamic>> stops;
  final String title;

  /// Injectable for tests; defaults to flutter_map's network tile provider.
  final TileProvider? tileProvider;

  const MapScreen({
    super.key,
    this.stops = const [],
    this.title = 'Route Map',
    this.tileProvider,
  });

  /// Map of the stops of an AI-generated [itinerary].
  factory MapScreen.fromItinerary(ItineraryModel itinerary,
          {Key? key, TileProvider? tileProvider}) =>
      MapScreen(
        key: key,
        tileProvider: tileProvider,
        title: itinerary.title.isEmpty ? 'Route Map' : itinerary.title,
        stops: [for (final s in itinerary.stops) s.toJson()],
      );

  static const _osmCopyrightUrl = 'https://www.openstreetmap.org/copyright';

  /// Stops with usable coordinates. The backend sends 0,0 when a place has
  /// no location, so those (and out-of-range values) are dropped instead of
  /// being drawn in the Gulf of Guinea.
  static List<MapStop> validStops(List<Map<String, dynamic>> stops) {
    final out = <MapStop>[];
    for (final s in stops) {
      final lat = (s['lat'] as num?)?.toDouble();
      final lng = (s['lng'] as num?)?.toDouble();
      if (lat == null || lng == null) continue;
      if (lat == 0 && lng == 0) continue;
      if (lat.abs() > 90 || lng.abs() > 180) continue;
      out.add(MapStop(
        name: s['name']?.toString() ?? '',
        point: LatLng(lat, lng),
        time: s['time']?.toString(),
        stopType: s['stop_type']?.toString(),
      ));
    }
    return out;
  }

  /// True when at least one stop can be shown on the map.
  static bool hasMappableStops(ItineraryModel itinerary) =>
      validStops([for (final s in itinerary.stops) s.toJson()]).isNotEmpty;

  @override
  Widget build(BuildContext context) {
    // Default centre: Chennai
    const fallbackCenter = LatLng(13.0827, 80.2707);
    final points = validStops(stops);

    final MapOptions options;
    if (points.length > 1) {
      options = MapOptions(
        initialCameraFit: CameraFit.coordinates(
          coordinates: [for (final p in points) p.point],
          padding: const EdgeInsets.all(56),
          maxZoom: 16,
        ),
      );
    } else {
      options = MapOptions(
        initialCenter: points.isEmpty ? fallbackCenter : points.first.point,
        initialZoom: points.isEmpty ? 11 : 15,
      );
    }

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        title: Text(title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.outfit(
                color: AppColors.textPrimary,
                fontWeight: FontWeight.w700,
                fontSize: 18)),
        iconTheme: const IconThemeData(color: AppColors.neonBlue),
      ),
      body: Stack(children: [
        FlutterMap(
          options: options,
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: AppConfig.osmUserAgentPackageName,
              tileProvider: tileProvider,
            ),
            MarkerLayer(
              markers: [
                for (var i = 0; i < points.length; i++)
                  Marker(
                    point: points[i].point,
                    width: 40,
                    height: 40,
                    child: Tooltip(
                      message: [
                        if (points[i].time?.isNotEmpty == true) points[i].time!,
                        points[i].name,
                      ].join(' · '),
                      child: Semantics(
                        label: 'Stop ${i + 1}: ${points[i].name}',
                        child: Container(
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: AppColors.neonBlue,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                            boxShadow: [
                              BoxShadow(
                                  color: AppColors.neonBlue.withValues(alpha: 0.5),
                                  blurRadius: 10),
                            ],
                          ),
                          child: Text('${i + 1}',
                              textScaler: TextScaler.noScaling,
                              style: GoogleFonts.outfit(
                                  color: Colors.black,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800)),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            RichAttributionWidget(
              alignment: AttributionAlignment.bottomLeft,
              attributions: [
                TextSourceAttribution(
                  'OpenStreetMap contributors',
                  onTap: () => openExternalUrl(context, _osmCopyrightUrl),
                ),
              ],
            ),
          ],
        ),
        if (points.isEmpty)
          Positioned(
            left: 16,
            right: 16,
            top: 16,
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.surface.withValues(alpha: 0.95),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.surfaceBorder),
              ),
              child: Text(
                "These stops don't have map locations yet.",
                textAlign: TextAlign.center,
                style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 13),
              ),
            ),
          ),
      ]),
    );
  }
}
