import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

/// The app bundles the Outfit font under assets/google_fonts/, so google_fonts
/// loads it from the asset bundle. Loading a font tells the engine that the
/// system fonts changed, which schedules a frame. If that happens while a
/// test's widget tree is being torn down, the test fails with "An animation is
/// still running". Load every weight once, before any widget is built, so later
/// lookups hit google_fonts' cache and nothing is loaded mid-test.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;
  for (final weight in const [
    FontWeight.w400,
    FontWeight.w500,
    FontWeight.w600,
    FontWeight.w700,
    FontWeight.w800,
  ]) {
    GoogleFonts.outfit(fontWeight: weight);
  }
  await GoogleFonts.pendingFonts();
  await testMain();
}
