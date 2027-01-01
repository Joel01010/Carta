/// Carta standalone configuration. There is no server and no secrets here:
/// each user enters their own Gemini API key in the app.
class AppConfig {
  /// Package name sent as the User-Agent for OpenStreetMap tile requests
  /// (required by the OSM tile usage policy).
  static const String osmUserAgentPackageName = 'com.joel01010.carta';

  /// User-Agent for Nominatim / Overpass requests (their usage policies ask
  /// for an identifying agent).
  static const String osmUserAgent = 'Carta/1.0 (com.joel01010.carta)';

  static const String privacyPolicyUrl =
      'https://joel01010.github.io/Carta/legal/privacy-policy.html';

  /// Where "Report" sends flagged AI content. Set at build time:
  ///   flutter build appbundle --dart-define=CARTA_REPORT_EMAIL=you@example.com
  static const String reportEmail = String.fromEnvironment('CARTA_REPORT_EMAIL');

  /// Where users create a free Gemini API key.
  static const String geminiKeyUrl = 'https://aistudio.google.com/apikey';
}
