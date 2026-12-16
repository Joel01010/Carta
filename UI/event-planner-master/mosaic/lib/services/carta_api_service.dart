import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/app_config.dart';
import '../models/chat_response.dart';

/// Exception thrown when a Carta backend call fails.
class CartaApiException implements Exception {
  final String message;
  final int? statusCode;
  const CartaApiException(this.message, {this.statusCode});

  /// True when the user's session is no longer valid and they must sign in again.
  bool get isAuthError => statusCode == 401;

  @override
  String toString() => 'CartaApiException: $message';
}

/// Returns the current access token, or null when signed out.
typedef AccessTokenGetter = String? Function();

/// Refreshes the session and returns the new access token, or null on failure.
typedef AccessTokenRefresher = Future<String?> Function();

/// Single HTTP service for all Carta backend calls.
///
/// Every `/api/*` request carries `Authorization: Bearer <supabase access token>`.
/// On a 401 the session is refreshed once and the request retried once.
class CartaApiService {
  CartaApiService({
    http.Client? client,
    String Function()? baseUrl,
    String? Function()? configError,
    AccessTokenGetter? accessToken,
    AccessTokenRefresher? refreshAccessToken,
  })  : _client = client ?? http.Client(),
        _baseUrl = baseUrl ?? (() => AppConfig.backendUrl),
        _configError = configError ?? (() => AppConfig.backendConfigError),
        _accessToken = accessToken ?? _supabaseAccessToken,
        _refreshAccessToken = refreshAccessToken ?? _supabaseRefresh;

  static final CartaApiService instance = CartaApiService();

  static const sessionExpiredMessage = 'Please sign in again.';

  final http.Client _client;
  final String Function() _baseUrl;
  final String? Function() _configError;
  final AccessTokenGetter _accessToken;
  final AccessTokenRefresher _refreshAccessToken;

  /// Debounce tracking — prevent duplicate rapid sends.
  DateTime? _lastSendTime;
  static const _debounceMs = 300;

  static String? _supabaseAccessToken() {
    try {
      return Supabase.instance.client.auth.currentSession?.accessToken;
    } catch (_) {
      return null; // Supabase not initialised
    }
  }

  static Future<String?> _supabaseRefresh() async {
    try {
      final res = await Supabase.instance.client.auth.refreshSession();
      return res.session?.accessToken;
    } catch (e) {
      debugPrint('CartaApiService: session refresh failed: $e');
      return null;
    }
  }

  // ── Core request helper ───────────────────────────────────────────────────

  /// Sends an authenticated request. Refreshes the session and retries once on 401.
  Future<http.Response> _send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    required Duration timeout,
  }) async {
    final configError = _configError();
    if (configError != null) {
      debugPrint('CartaApiService: backend misconfigured: $configError');
      throw const CartaApiException(
          'Carta is not configured correctly. Please update the app.');
    }
    final uri = Uri.parse('${_baseUrl()}$path');

    Future<http.Response> attempt(String token) async {
      final request = http.Request(method, uri)
        ..headers['Authorization'] = 'Bearer $token'
        ..headers['Accept'] = 'application/json';
      if (body != null) {
        request.headers['Content-Type'] = 'application/json';
        request.body = jsonEncode(body);
      }
      final streamed = await _client.send(request).timeout(timeout);
      return http.Response.fromStream(streamed).timeout(timeout);
    }

    try {
      var token = _accessToken();
      var refreshed = false;
      if (token == null) {
        token = await _refreshAccessToken();
        refreshed = true;
      }
      if (token == null) {
        throw const CartaApiException(sessionExpiredMessage, statusCode: 401);
      }
      var resp = await attempt(token);
      if (resp.statusCode == 401) {
        if (refreshed) {
          throw const CartaApiException(sessionExpiredMessage, statusCode: 401);
        }
        token = await _refreshAccessToken();
        if (token == null) {
          throw const CartaApiException(sessionExpiredMessage, statusCode: 401);
        }
        resp = await attempt(token);
        if (resp.statusCode == 401) {
          throw const CartaApiException(sessionExpiredMessage, statusCode: 401);
        }
      }
      debugPrint('$method $path → ${resp.statusCode} (${resp.body.length} bytes)');
      return resp;
    } on TimeoutException {
      throw const CartaApiException('Request timed out. Please try again.');
    } on http.ClientException catch (e) {
      debugPrint('CartaApiService network error: ${e.message}');
      throw const CartaApiException("Can't reach Carta. Check your connection.");
    }
  }

  CartaApiException _errorFrom(http.Response resp) {
    String? detail;
    try {
      final decoded = jsonDecode(resp.body);
      if (decoded is Map && decoded['detail'] is String) {
        detail = decoded['detail'] as String;
      }
    } catch (_) {
      // Non-JSON error body — fall through to the generic message.
    }
    return CartaApiException(
      detail ?? 'Server error (${resp.statusCode}). Please try again.',
      statusCode: resp.statusCode,
    );
  }

  // ── Endpoints ─────────────────────────────────────────────────────────────

  /// POST /api/chat — 60s timeout (LangGraph pipeline is slow).
  Future<ChatResponse> sendChat({
    required String message,
    Map<String, dynamic>? previousItinerary,
  }) async {
    // Debounce: reject if called within 300ms of last send
    final now = DateTime.now();
    if (_lastSendTime != null &&
        now.difference(_lastSendTime!).inMilliseconds < _debounceMs) {
      throw const CartaApiException('Please wait a moment before sending again.');
    }
    _lastSendTime = now;

    final resp = await _send(
      'POST',
      '/api/chat',
      body: {
        'message': message,
        if (previousItinerary != null) 'previous_itinerary': previousItinerary,
      },
      timeout: const Duration(seconds: 60),
    );
    if (resp.statusCode != 200) throw _errorFrom(resp);

    try {
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      return ChatResponse.fromJson(json);
    } catch (e) {
      debugPrint('ChatResponse parse error: $e');
      throw const CartaApiException('Received a response but couldn\'t read it.');
    }
  }

  /// POST /api/rate — 10s timeout, fire-and-forget.
  Future<bool> rateStop({
    required String stopId,
    required String rating,
  }) async {
    try {
      final resp = await _send(
        'POST',
        '/api/rate',
        body: {'stop_id': stopId, 'rating': rating},
        timeout: const Duration(seconds: 10),
      );
      return resp.statusCode == 200;
    } catch (e) {
      debugPrint('CartaApiService.rateStop error: $e');
      return false;
    }
  }

  /// GET /api/profile — the signed-in user's profile, or null if none exists.
  Future<Map<String, dynamic>?> getProfile() async {
    try {
      final resp = await _send('GET', '/api/profile',
          timeout: const Duration(seconds: 10));
      if (resp.statusCode == 200) {
        return jsonDecode(resp.body) as Map<String, dynamic>;
      }
      return null;
    } catch (e) {
      debugPrint('CartaApiService.getProfile error: $e');
      return null;
    }
  }

  /// DELETE /api/account — permanently deletes all of the user's data and
  /// their auth user. Throws [CartaApiException] on failure.
  Future<void> deleteAccount() async {
    final resp = await _send('DELETE', '/api/account',
        timeout: const Duration(seconds: 30));
    if (resp.statusCode != 200) throw _errorFrom(resp);
  }

  /// POST /api/report — flag an AI reply or itinerary. Throws on failure.
  Future<void> reportContent({
    required String reason,
    String? messageText,
    String? itineraryTitle,
  }) async {
    final resp = await _send(
      'POST',
      '/api/report',
      body: {
        'reason': reason,
        if (messageText != null && messageText.isNotEmpty)
          'message_text': messageText,
        if (itineraryTitle != null && itineraryTitle.isNotEmpty)
          'itinerary_title': itineraryTitle,
      },
      timeout: const Duration(seconds: 15),
    );
    if (resp.statusCode != 200) throw _errorFrom(resp);
  }
}
