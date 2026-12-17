import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mosaic/core/app_config.dart';
import 'package:mosaic/models/chat_response.dart';
import 'package:mosaic/screens/map_screen.dart';

const _itinerary = ItineraryModel(
  title: 'Saturday',
  date: '2026-12-19',
  totalCostEstimate: 800,
  summary: '',
  stops: [
    StopModel(time: '09:00', stopType: 'meal', name: 'Idli', lat: 13.04, lng: 80.23),
    StopModel(time: '11:00', stopType: 'event', name: 'Museum', lat: 12.82, lng: 80.24),
    StopModel(time: '19:00', stopType: 'drinks', name: 'No location', lat: 0, lng: 0),
  ],
);

/// Serves a 1x1 transparent PNG instead of hitting the network.
class _FakeTiles extends TileProvider {
  static final _png = Uint8List.fromList(const [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48,
    0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00,
    0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78,
    0x9C, 0x63, 0x00, 0x01, 0x00, 0x00, 0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
    0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
  ]);

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) => MemoryImage(_png);
}

void main() {
  testWidgets('map shows numbered markers for located stops, OSM user agent and attribution',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(home: MapScreen.fromItinerary(_itinerary, tileProvider: _FakeTiles())));
    await tester.pump(const Duration(milliseconds: 500));

    final tiles = tester.widget<TileLayer>(find.byType(TileLayer));
    expect(tiles.tileProvider.headers['User-Agent'], 'flutter_map (com.joel01010.carta)');
    expect(AppConfig.osmUserAgentPackageName, 'com.joel01010.carta');
    expect(find.byType(RichAttributionWidget), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('3'), findsNothing, reason: 'the 0,0 stop has no real location');
    expect(find.text('Saturday'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
