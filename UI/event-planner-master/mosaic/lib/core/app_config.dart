import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

/// Carta environment configuration — all values loaded from assets/.env via flutter_dotenv.
/// NEVER hardcode secrets here.
class AppConfig {
  /// Android-emulator address of a locally running backend. Only ever used in
  /// debug/profile builds when BACKEND_URL is not set.
  static const String devBackendUrl = 'http://10.0.2.2:8000';

  /// Auth user-metadata flag set once onboarding has saved the profile. It is
  /// persisted with the session, so the auth gate can read it offline.
  static const String onboardedMetadataKey = 'carta_onboarded';

  /// Package name sent as the User-Agent for OpenStreetMap tile requests
  /// (required by the OSM tile usage policy).
  static const String osmUserAgentPackageName = 'com.joel01010.carta';

  static String get supabaseUrl => _env('SUPABASE_URL');
  static String get supabaseAnonKey => _env('SUPABASE_ANON_KEY');
  static String get powersyncUrl => _env('POWERSYNC_URL');
  static String get privacyPolicyUrl => _env('PRIVACY_POLICY_URL');
  static String get accountDeletionUrl => _env('ACCOUNT_DELETION_URL');

  /// Base URL of the Carta backend, or an empty string when it is
  /// misconfigured (see [backendConfigError]).
  static String get backendUrl => resolveBackendUrl(
        _env('BACKEND_URL'),
        isRelease: kReleaseMode,
      ).url;

  /// Human-readable reason why the backend can't be used, or null when the
  /// configuration is valid. Only release builds can be misconfigured: they
  /// require an https BACKEND_URL and never fall back to the emulator address.
  static String? get backendConfigError => resolveBackendUrl(
        _env('BACKEND_URL'),
        isRelease: kReleaseMode,
      ).error;

  /// Pure resolution logic, exposed for tests.
  static ({String url, String? error}) resolveBackendUrl(
    String raw, {
    required bool isRelease,
  }) {
    final value = raw.trim();
    final normalized =
        value.endsWith('/') ? value.substring(0, value.length - 1) : value;

    if (!isRelease) {
      return (url: normalized.isEmpty ? devBackendUrl : normalized, error: null);
    }
    if (normalized.isEmpty) {
      return (url: '', error: 'BACKEND_URL is not set for this release build.');
    }
    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return (url: '', error: 'BACKEND_URL must be an https:// URL in release builds.');
    }
    return (url: normalized, error: null);
  }

  static String _env(String key) {
    if (!dotenv.isInitialized) return '';
    return dotenv.env[key]?.trim() ?? '';
  }
}
