import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/app_config.dart';
import '../models/chat_response.dart';
import 'local_store.dart';
import 'local_write_service.dart' show normalizeStopType, normalizePlanDate;

/// Broad category of a [CartaApiException], so screens can react differently.
/// [auth] means the Gemini API key is missing or was rejected.
enum CartaApiErrorKind { network, timeout, auth, server, debounced, config, parse }

/// Exception thrown when planning fails.
class CartaApiException implements Exception {
  final String message;
  final int? statusCode;
  final CartaApiErrorKind kind;
  const CartaApiException(
    this.message, {
    this.statusCode,
    CartaApiErrorKind? kind,
  }) : kind = kind ??
            (statusCode == 401 ? CartaApiErrorKind.auth : CartaApiErrorKind.server);

  bool get isAuthError => kind == CartaApiErrorKind.auth;

  bool get isConnectivityError =>
      kind == CartaApiErrorKind.network || kind == CartaApiErrorKind.timeout;

  @override
  String toString() => 'CartaApiException: $message';
}

/// A real place near the plan's area, from OpenStreetMap.
class NearbyPlace {
  final String name;
  final String kind; // restaurant, cafe, bar, cinema, …
  final double lat;
  final double lng;
  final String? address;
  final String? cuisine;
  final String? website;
  const NearbyPlace({
    required this.name,
    required this.kind,
    required this.lat,
    required this.lng,
    this.address,
    this.cuisine,
    this.website,
  });

  Map<String, dynamic> toPromptJson() => {
        'name': name,
        'kind': kind,
        if (cuisine != null) 'cuisine': cuisine,
        if (address != null) 'address': address,
      };
}

/// Plans evenings on the phone: the app calls Gemini directly with the
/// user's own API key, and grounds the plan in real places from
/// OpenStreetMap (Nominatim to find the area, Overpass for venues nearby).
///
/// Flow per message:
///   1. Gemini reads the message (+ current plan) → city, area, date, time,
///      budget, mood, or a plain chat reply when no plan is wanted.
///   2. OpenStreetMap: up to 60 restaurants, cafés, bars and venues nearby.
///      Best effort — planning still works when this fails.
///   3. Gemini builds the plan from the profile, past ratings and those
///      places. Stops that match a real place get its map position.
class CartaApiService {
  CartaApiService({
    http.Client? client,
    String Function()? apiKey,
    Map<String, dynamic>? Function()? profile,
    List<Map<String, dynamic>> Function()? ratings,
    DateTime Function()? now,
  })  : _client = client ?? http.Client(),
        _apiKey = apiKey ?? (() => LocalStore.instance.geminiApiKey),
        _profile = profile ?? (() => LocalStore.instance.profile),
        _ratings = ratings ?? (() => LocalStore.instance.rows('stop_ratings')),
        _now = now ?? DateTime.now;

  static final CartaApiService instance = CartaApiService();

  static const missingKeyMessage =
      'Add your Gemini API key in Settings (⚙️ at the top) so Carta can plan. '
      'You can get a free key at aistudio.google.com.';
  static const badKeyMessage =
      'Gemini rejected your API key. Check it in Settings.';
  static const offlineMessage =
      'Carta needs an internet connection to create new plans. '
      'Check your connection and try again.';
  static const timeoutMessage =
      'Carta is taking too long to respond. Please try again.';
  static const quotaMessage =
      "Your Gemini key has reached its usage limit for now. Try again in a minute, "
      'or check your quota at aistudio.google.com.';

  /// Tried in order: the next model is used when one is busy or unavailable.
  static const models = ['gemini-2.5-flash', 'gemini-2.5-flash-lite'];

  static const _geminiBase = 'https://generativelanguage.googleapis.com/v1beta/models';
  static const _nominatim = 'https://nominatim.openstreetmap.org/search';
  static const _overpass = 'https://overpass-api.de/api/interpreter';

  final http.Client _client;
  final String Function() _apiKey;
  final Map<String, dynamic>? Function() _profile;
  final List<Map<String, dynamic>> Function() _ratings;
  final DateTime Function() _now;

  DateTime? _lastSendTime;
  static const _debounceMs = 300;

  /// India time (the app's cities are all in India).
  DateTime get _nowIst => _now().toUtc().add(const Duration(hours: 5, minutes: 30));

  // ── Public API ────────────────────────────────────────────────────────────

  /// Answers a chat message, usually with a plan.
  ///
  /// [previousItinerary] is the plan on screen: follow-ups edit it. With
  /// [regenerate], a different plan is made for the same request.
  Future<ChatResponse> sendChat({
    required String message,
    Map<String, dynamic>? previousItinerary,
    bool regenerate = false,
  }) async {
    final now = DateTime.now();
    if (_lastSendTime != null &&
        now.difference(_lastSendTime!).inMilliseconds < _debounceMs) {
      throw const CartaApiException('Please wait a moment before sending again.',
          kind: CartaApiErrorKind.debounced);
    }
    _lastSendTime = now;

    final text = message.trim();
    if (text.isEmpty) {
      throw const CartaApiException('Please type a message first.',
          statusCode: 400, kind: CartaApiErrorKind.parse);
    }
    if (_apiKey().trim().isEmpty) {
      throw const CartaApiException(missingKeyMessage, kind: CartaApiErrorKind.auth);
    }

    final previousContext = previousItinerary?['request_context'] is Map
        ? Map<String, dynamic>.from(previousItinerary!['request_context'] as Map)
        : null;

    final intent = await _parseIntent(text, previousItinerary);
    if (intent['wants_plan'] != true && !regenerate) {
      final reply = intent['reply']?.toString().trim();
      return ChatResponse(
        reply: (reply == null || reply.isEmpty)
            ? 'Tell me the area, time and budget and I\'ll plan your evening.'
            : reply,
      );
    }

    final context = _requestContext(intent, previousContext);
    final places = await findNearbyPlaces(context);
    return _plan(text, context, places, previousItinerary, regenerate);
  }

  // ── Step 1: understand the request ────────────────────────────────────────

  Future<Map<String, dynamic>> _parseIntent(
      String message, Map<String, dynamic>? previous) async {
    final profile = _profile() ?? const {};
    final prompt = '''
You read messages sent to Carta, an evening planner for Indian cities.
Today is ${_isoDate(_nowIst)} (${_weekday(_nowIst)}), time ${_hhmm(_nowIst)} India time.
User's home city: ${profile['city'] ?? 'unknown'}. Usual budget: ₹${profile['budget_max'] ?? 2000}.
${previous != null ? 'Plan currently on screen (the user may be asking to change it):\n${jsonEncode(_compactPlan(previous))}' : 'No plan on screen yet.'}

Message: """$message"""

Return JSON with these keys:
- wants_plan: true if the user wants a new or changed plan/itinerary/suggestions for going out; false for greetings, thanks or unrelated questions.
- reply: when wants_plan is false, a short friendly answer (max 2 sentences) steering back to planning; otherwise "".
- city: city for the plan (the home city unless another is named).
- area: neighbourhood or landmark named, or "" if none.
- date: YYYY-MM-DD of the outing (resolve "tonight", "saturday", etc.; default today, or tomorrow if it is after 22:00).
- start_time: HH:MM 24h start (default 19:00; later than now if the date is today).
- budget: total rupees per person for the evening (use the usual budget if none given).
- mood: a few words on the vibe wanted ("" if none).
- constraints: other requirements as a short phrase ("" if none).''';
    final json = await _gemini(prompt, temperature: 0.1);
    if (json is! Map) {
      throw const CartaApiException("Carta couldn't understand that. Please try rephrasing.",
          kind: CartaApiErrorKind.parse);
    }
    return Map<String, dynamic>.from(json);
  }

  /// Merges the parsed request with the one the current plan was built for,
  /// so "make it cheaper" keeps the same area, date and mood.
  Map<String, dynamic> _requestContext(
      Map<String, dynamic> intent, Map<String, dynamic>? previous) {
    final profile = _profile() ?? const {};
    String pick(String key, [Object? fallback]) {
      final v = intent[key]?.toString().trim() ?? '';
      if (v.isNotEmpty) return v;
      final p = previous?[key]?.toString().trim() ?? '';
      if (p.isNotEmpty) return p;
      return fallback?.toString() ?? '';
    }

    final budget = (intent['budget'] is num)
        ? (intent['budget'] as num).round()
        : int.tryParse('${intent['budget']}') ??
            (previous?['budget'] as num?)?.round() ??
            (profile['budget_max'] as num?)?.round() ??
            2000;
    return {
      'city': pick('city', profile['city'] ?? 'Chennai'),
      'area': pick('area'),
      'date': normalizePlanDate(pick('date', _isoDate(_nowIst))),
      'start_time': pick('start_time', '19:00'),
      'budget': budget.clamp(100, 100000),
      'mood': pick('mood'),
      'constraints': pick('constraints'),
    };
  }

  // ── Step 2: real places nearby (OpenStreetMap) ────────────────────────────

  /// Up to 60 named places near the area. Returns [] on any failure.
  Future<List<NearbyPlace>> findNearbyPlaces(Map<String, dynamic> context) async {
    try {
      final city = context['city']?.toString() ?? '';
      final area = context['area']?.toString() ?? '';
      final query = [if (area.isNotEmpty) area, city, 'India'].join(', ');
      final geo = await _client
          .get(
            Uri.parse(_nominatim).replace(queryParameters: {
              'q': query,
              'format': 'json',
              'limit': '1',
              'countrycodes': 'in',
            }),
            headers: {'User-Agent': AppConfig.osmUserAgent},
          )
          .timeout(const Duration(seconds: 10));
      if (geo.statusCode != 200) return const [];
      final hits = jsonDecode(geo.body);
      if (hits is! List || hits.isEmpty) return const [];
      final lat = double.tryParse('${hits.first['lat']}');
      final lng = double.tryParse('${hits.first['lon']}');
      if (lat == null || lng == null) return const [];

      final maxKm = ((_profile()?['max_distance_km'] as num?) ?? 5).toDouble();
      final radius = (math.min(maxKm, area.isEmpty ? 6.0 : 3.0) * 1000).round();
      final q = '[out:json][timeout:20];('
          'nwr(around:$radius,$lat,$lng)[name][amenity~"^(restaurant|cafe|bar|pub|fast_food|ice_cream|food_court|biergarten|cinema|theatre|arts_centre|nightclub)\$"];'
          'nwr(around:$radius,$lat,$lng)[name][tourism~"^(museum|gallery|attraction)\$"];'
          'nwr(around:$radius,$lat,$lng)[name][leisure~"^(park|bowling_alley|amusement_arcade|escape_game)\$"];'
          ');out center 150;';
      final resp = await _client
          .post(Uri.parse(_overpass),
              headers: {'User-Agent': AppConfig.osmUserAgent},
              body: {'data': q})
          .timeout(const Duration(seconds: 25));
      if (resp.statusCode != 200) return const [];
      return parseOverpass(jsonDecode(resp.body), limit: 60);
    } catch (e) {
      debugPrint('CartaApiService: place lookup skipped: $e');
      return const [];
    }
  }

  /// Turns an Overpass response into places, a balanced mix of kinds.
  static List<NearbyPlace> parseOverpass(Object? json, {int limit = 60}) {
    if (json is! Map || json['elements'] is! List) return const [];
    final byKind = <String, List<NearbyPlace>>{};
    final seen = <String>{};
    for (final e in json['elements'] as List) {
      if (e is! Map) continue;
      final tags = e['tags'] is Map ? Map<String, dynamic>.from(e['tags'] as Map) : null;
      final name = tags?['name']?.toString().trim() ?? '';
      if (name.isEmpty || !seen.add(name.toLowerCase())) continue;
      final center = e['center'] is Map ? e['center'] as Map : e;
      final lat = (center['lat'] as num?)?.toDouble();
      final lng = (center['lon'] as num?)?.toDouble();
      if (lat == null || lng == null) continue;
      final kind = (tags!['amenity'] ?? tags['tourism'] ?? tags['leisure'] ?? 'place').toString();
      final street = [tags['addr:housenumber'], tags['addr:street']]
          .whereType<String>()
          .join(' ')
          .trim();
      final suburb = (tags['addr:suburb'] ?? tags['addr:city'])?.toString();
      final address = [if (street.isNotEmpty) street, if (suburb != null) suburb].join(', ');
      byKind.putIfAbsent(kind, () => []).add(NearbyPlace(
            name: name,
            kind: kind,
            lat: lat,
            lng: lng,
            address: address.isEmpty ? null : address,
            cuisine: tags['cuisine']?.toString(),
            website: (tags['website'] ?? tags['contact:website'])?.toString(),
          ));
    }
    // Round-robin across kinds so restaurants don't crowd out everything else.
    final out = <NearbyPlace>[];
    final lists = byKind.values.toList();
    for (var i = 0; out.length < limit; i++) {
      var added = false;
      for (final l in lists) {
        if (i < l.length && out.length < limit) {
          out.add(l[i]);
          added = true;
        }
      }
      if (!added) break;
    }
    return out;
  }

  // ── Step 3: build the plan ────────────────────────────────────────────────

  Future<ChatResponse> _plan(
    String message,
    Map<String, dynamic> context,
    List<NearbyPlace> places,
    Map<String, dynamic>? previous,
    bool regenerate,
  ) async {
    final profile = _profile() ?? const {};
    final ratings = _ratings();
    final liked = [for (final r in ratings) if (r['rating'] == 'liked') r['stop_name']]
        .whereType<String>()
        .take(15)
        .toList();
    final skipped = [for (final r in ratings) if (r['rating'] == 'skipped') r['stop_name']]
        .whereType<String>()
        .take(15)
        .toList();

    final prompt = '''
You are Carta, a friendly evening planner for Indian cities. Build one evening plan.

Request: """$message"""
Plan details: ${jsonEncode(context)}
User tastes: cuisines ${jsonEncode(profile['preferred_cuisines'] ?? [])}, events ${jsonEncode(profile['liked_event_types'] ?? [])}, max travel ${profile['max_distance_km'] ?? 10} km.
${liked.isNotEmpty ? 'Places they liked before: ${liked.join('; ')}.' : ''}
${skipped.isNotEmpty ? 'Places they skipped before (avoid similar): ${skipped.join('; ')}.' : ''}
${previous != null && !regenerate ? 'Current plan to modify as asked (keep what the user did not ask to change):\n${jsonEncode(_compactPlan(previous))}' : ''}
${previous != null && regenerate ? 'Make a clearly DIFFERENT plan from this one (different places):\n${jsonEncode(_compactPlan(previous))}' : ''}
${places.isNotEmpty ? 'Real places near the area (from OpenStreetMap). Pick meal, drinks and venue stops from this list and copy names exactly:\n${jsonEncode([for (final p in places) p.toPromptJson()])}' : 'No place list is available: suggest well-known, long-running places in that area and say in notes that timings should be checked.'}

Rules:
- 2 to 4 stops in time order starting at ${context['start_time']} on ${context['date']}, with realistic travel gaps.
- stop_type is one of: meal, event, drinks, fuel.
- Keep total_cost_estimate (per person, rupees) at or under ${context['budget']}; cost_estimate per stop in rupees.
- Never invent ticket links, phone numbers or prices you can't estimate; external_url only if you are sure it is the venue's official site, else "".
- For events, prefer venue types (cinema, theatre, gallery, park) from the list; do not claim a specific show is on unless the user named it.
- reply: 1–2 upbeat sentences introducing the plan (mention what changed for an edit).

Return JSON: {"reply": str, "itinerary": {"title": str, "date": "YYYY-MM-DD", "summary": str, "total_cost_estimate": int, "stops": [{"time": "HH:MM", "stop_type": str, "name": str, "address": str, "cost_estimate": int, "duration_mins": int, "notes": str, "external_url": str}]}}''';

    final json = await _gemini(prompt, temperature: regenerate ? 1.0 : 0.6);
    return buildResponse(json, context, places);
  }

  /// Validates the model's JSON and fills in map positions from [places].
  static ChatResponse buildResponse(
      Object? json, Map<String, dynamic> context, List<NearbyPlace> places) {
    if (json is! Map || json['itinerary'] is! Map) {
      throw const CartaApiException("Carta couldn't put a plan together. Please try again.",
          kind: CartaApiErrorKind.parse);
    }
    final itin = Map<String, dynamic>.from(json['itinerary'] as Map);
    final rawStops = itin['stops'] is List ? itin['stops'] as List : const [];
    final stops = <Map<String, dynamic>>[];
    for (final s in rawStops) {
      if (s is! Map) continue;
      final stop = Map<String, dynamic>.from(s);
      final name = stop['name']?.toString().trim() ?? '';
      if (name.isEmpty) continue;
      stop['stop_type'] = normalizeStopType(stop['stop_type']?.toString());
      final place = _matchPlace(name, places);
      if (place != null) {
        stop['lat'] = place.lat;
        stop['lng'] = place.lng;
        final addr = stop['address']?.toString().trim() ?? '';
        if (addr.isEmpty && place.address != null) stop['address'] = place.address;
        final url = stop['external_url']?.toString().trim() ?? '';
        if (url.isEmpty && place.website != null) stop['external_url'] = place.website;
      } else {
        stop.remove('lat');
        stop.remove('lng');
      }
      final url = stop['external_url']?.toString().trim() ?? '';
      if (!url.startsWith('http')) stop['external_url'] = null;
      stops.add(stop);
    }
    if (stops.isEmpty) {
      throw const CartaApiException("Carta couldn't put a plan together. Please try again.",
          kind: CartaApiErrorKind.parse);
    }
    stops.sort((a, b) => '${a['time']}'.compareTo('${b['time']}'));
    final total = stops.fold<int>(
        0, (sum, s) => sum + ((s['cost_estimate'] as num?)?.round() ?? 0));
    itin['stops'] = stops;
    itin['total_cost_estimate'] = total;
    itin['date'] = normalizePlanDate(itin['date']?.toString() ?? context['date']?.toString());
    itin['request_context'] = context;

    var reply = json['reply']?.toString().trim() ?? '';
    if (reply.isEmpty) reply = 'Here\'s a plan for your evening!';
    final budget = (context['budget'] as num?)?.round();
    if (budget != null && total > budget) {
      reply += ' Heads up: this comes to about ₹$total, a little over your ₹$budget budget.';
    }
    return ChatResponse(reply: reply, itinerary: ItineraryModel.fromJson(itin));
  }

  static NearbyPlace? _matchPlace(String name, List<NearbyPlace> places) {
    String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    final n = norm(name);
    if (n.isEmpty) return null;
    for (final p in places) {
      if (norm(p.name) == n) return p;
    }
    for (final p in places) {
      final pn = norm(p.name);
      if (pn.length >= 4 && (n.contains(pn) || pn.contains(n))) return p;
    }
    return null;
  }

  static Map<String, dynamic> _compactPlan(Map<String, dynamic> plan) => {
        'title': plan['title'],
        'date': plan['date'],
        'total_cost_estimate': plan['total_cost_estimate'],
        'stops': [
          for (final s in (plan['stops'] as List? ?? const []))
            if (s is Map)
              {
                'time': s['time'],
                'stop_type': s['stop_type'],
                'name': s['name'],
                'cost_estimate': s['cost_estimate'],
              }
        ],
        if (plan['request_context'] != null) 'request_context': plan['request_context'],
      };

  // ── Gemini ────────────────────────────────────────────────────────────────

  /// Calls Gemini with JSON output and returns the decoded JSON.
  Future<Object?> _gemini(String prompt, {required double temperature}) async {
    final key = _apiKey().trim();
    CartaApiException? last;
    for (final model in models) {
      try {
        final resp = await _client
            .post(
              Uri.parse('$_geminiBase/$model:generateContent'),
              headers: {'Content-Type': 'application/json', 'x-goog-api-key': key},
              body: jsonEncode({
                'contents': [
                  {
                    'role': 'user',
                    'parts': [
                      {'text': prompt}
                    ]
                  }
                ],
                'generationConfig': {
                  'temperature': temperature,
                  'responseMimeType': 'application/json',
                },
              }),
            )
            .timeout(const Duration(seconds: 45));
        if (resp.statusCode == 200) return _decodeGemini(resp.body);
        last = _errorFrom(resp);
        // Bad key or bad request: another model won't help.
        if (last.kind == CartaApiErrorKind.auth || resp.statusCode == 400) throw last;
      } on CartaApiException catch (e) {
        if (e.kind == CartaApiErrorKind.auth || e.statusCode == 400) rethrow;
        last = e;
      } on TimeoutException {
        last = const CartaApiException(timeoutMessage, kind: CartaApiErrorKind.timeout);
      } on http.ClientException catch (e) {
        debugPrint('Gemini network error: ${e.message}');
        throw const CartaApiException(offlineMessage, kind: CartaApiErrorKind.network);
      } on Exception catch (e) {
        debugPrint('Gemini network error: $e');
        throw const CartaApiException(offlineMessage, kind: CartaApiErrorKind.network);
      }
    }
    throw last ??
        const CartaApiException('Carta is having trouble right now. Please try again later.');
  }

  static Object? _decodeGemini(String body) {
    try {
      final data = jsonDecode(body) as Map;
      final candidates = data['candidates'] as List?;
      final parts = (candidates?.first as Map?)?['content']?['parts'] as List?;
      final text = parts
              ?.map((p) => (p as Map)['text'])
              .whereType<String>()
              .join() ??
          '';
      return jsonDecode(_stripFences(text));
    } catch (e) {
      debugPrint('Gemini parse error: $e');
      throw const CartaApiException("Received a reply but couldn't read it. Please try again.",
          kind: CartaApiErrorKind.parse);
    }
  }

  static String _stripFences(String s) {
    final t = s.trim();
    if (!t.startsWith('```')) return t;
    return t.replaceFirst(RegExp(r'^```[a-zA-Z]*\s*'), '').replaceFirst(RegExp(r'```\s*$'), '');
  }

  static CartaApiException _errorFrom(http.Response resp) {
    var status = '';
    var reason = '';
    try {
      final err = (jsonDecode(resp.body) as Map)['error'] as Map?;
      status = err?['status']?.toString() ?? '';
      reason = jsonEncode(err?['details'] ?? '');
    } catch (_) {}
    debugPrint('Gemini error ${resp.statusCode} $status');
    if (resp.statusCode == 401 ||
        resp.statusCode == 403 ||
        reason.contains('API_KEY_INVALID') ||
        status == 'PERMISSION_DENIED' ||
        status == 'UNAUTHENTICATED') {
      return CartaApiException(badKeyMessage,
          statusCode: resp.statusCode, kind: CartaApiErrorKind.auth);
    }
    if (resp.statusCode == 429) {
      return const CartaApiException(quotaMessage, statusCode: 429);
    }
    if (resp.statusCode == 400) {
      return const CartaApiException("Carta couldn't handle that request. Please try rephrasing.",
          statusCode: 400);
    }
    return CartaApiException(
        'Carta is having trouble right now (error ${resp.statusCode}). Please try again later.',
        statusCode: resp.statusCode);
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  static String _two(int v) => v.toString().padLeft(2, '0');
  static String _isoDate(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';
  static String _hhmm(DateTime d) => '${_two(d.hour)}:${_two(d.minute)}';
  static String _weekday(DateTime d) =>
      const ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'][d.weekday - 1];
}
