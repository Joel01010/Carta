import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// The single on-device user of the standalone app. Rows keep a `user_id`
/// column so the row shapes match the original database tables.
const localUserId = 'local';

/// Random v4 UUID (no extra package needed).
String newUuid() {
  final r = Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}

/// Where the store's JSON is kept. Swapped for an in-memory one in tests.
abstract class StoreFile {
  Future<String?> read();
  Future<void> write(String contents);
  Future<void> delete();
}

/// `carta_data.json` in the app's private documents folder. Other apps can't
/// read it, and Android removes it when the app is uninstalled.
class DocumentsStoreFile implements StoreFile {
  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/carta_data.json');
  }

  @override
  Future<String?> read() async {
    final f = await _file();
    return await f.exists() ? f.readAsString() : null;
  }

  @override
  Future<void> write(String contents) async {
    final f = await _file();
    // Write to a temp file, then rename, so a crash never leaves half a file.
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(contents, flush: true);
    await tmp.rename(f.path);
  }

  @override
  Future<void> delete() async {
    final f = await _file();
    if (await f.exists()) await f.delete();
  }
}

class MemoryStoreFile implements StoreFile {
  String? contents;
  MemoryStoreFile([this.contents]);
  @override
  Future<String?> read() async => contents;
  @override
  Future<void> write(String c) async => contents = c;
  @override
  Future<void> delete() async => contents = null;
}

/// All of the user's data, kept on the phone only.
///
/// Tables (lists of rows with the same columns as the original Supabase
/// tables): `itineraries`, `itinerary_stops`, `booking_status`,
/// `stop_ratings`, `ai_reports`. Plus `profile` (one row or null) and
/// `settings` (the Gemini API key).
class LocalStore {
  LocalStore({StoreFile? file}) : _file = file ?? DocumentsStoreFile();

  static LocalStore instance = LocalStore();

  static const tables = [
    'itineraries',
    'itinerary_stops',
    'booking_status',
    'stop_ratings',
    'ai_reports',
  ];

  final StoreFile _file;
  Map<String, dynamic> _data = _empty();
  bool _loaded = false;
  Future<void> _pending = Future.value();

  /// Ticks after every change, so screens can re-read.
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  static Map<String, dynamic> _empty() => {
        'version': 1,
        'profile': null,
        'settings': <String, dynamic>{},
        for (final t in tables) t: <dynamic>[],
      };

  bool get isLoaded => _loaded;

  Future<void> load() async {
    if (_loaded) return;
    try {
      final raw = await _file.read();
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _data = {..._empty(), ...Map<String, dynamic>.from(decoded)};
        }
      }
    } catch (e) {
      // A corrupt file must not stop the app from starting.
      debugPrint('LocalStore: could not read data, starting empty: $e');
      _data = _empty();
    }
    _loaded = true;
  }

  Future<void> _save() {
    final snapshot = jsonEncode(_data);
    // Serialise writes so an older snapshot never lands after a newer one.
    _pending = _pending.then((_) => _file.write(snapshot)).catchError((Object e) {
      debugPrint('LocalStore: save failed: $e');
    });
    changes.value++;
    return _pending;
  }

  // ── Rows ─────────────────────────────────────────────────────────────────

  List<Map<String, dynamic>> rows(String table) => [
        for (final r in (_data[table] as List? ?? const []))
          Map<String, dynamic>.from(r as Map),
      ];

  Future<void> insert(String table, List<Map<String, dynamic>> newRows) {
    final now = DateTime.now().toUtc().toIso8601String();
    (_data[table] as List).addAll([
      for (final r in newRows) {'created_at': now, ...r},
    ]);
    return _save();
  }

  /// Returns false when no row has that id.
  Future<bool> update(String table, String id, Map<String, dynamic> values) async {
    final list = _data[table] as List;
    final i = list.indexWhere((r) => (r as Map)['id'] == id);
    if (i < 0) return false;
    list[i] = {...Map<String, dynamic>.from(list[i] as Map), ...values};
    await _save();
    return true;
  }

  Future<void> deleteWhere(String table, bool Function(Map<String, dynamic> row) test) {
    (_data[table] as List).removeWhere((r) => test(Map<String, dynamic>.from(r as Map)));
    return _save();
  }

  /// Deletes a saved plan with its stops, their bookings and ratings.
  Future<bool> deletePlan(String itineraryId) async {
    final stopIds = {
      for (final s in rows('itinerary_stops'))
        if (s['itinerary_id'] == itineraryId) s['id'],
    };
    final before = (_data['itineraries'] as List).length;
    (_data['itineraries'] as List).removeWhere((r) => (r as Map)['id'] == itineraryId);
    if ((_data['itineraries'] as List).length == before) return false;
    (_data['itinerary_stops'] as List)
        .removeWhere((r) => (r as Map)['itinerary_id'] == itineraryId);
    (_data['booking_status'] as List)
        .removeWhere((r) => stopIds.contains((r as Map)['itinerary_stop_id']));
    (_data['stop_ratings'] as List)
        .removeWhere((r) => stopIds.contains((r as Map)['itinerary_stop_id']));
    await _save();
    return true;
  }

  // ── Profile and settings ─────────────────────────────────────────────────

  Map<String, dynamic>? get profile => _data['profile'] is Map
      ? Map<String, dynamic>.from(_data['profile'] as Map)
      : null;

  bool get hasProfile => profile != null;

  Future<void> saveProfile(Map<String, dynamic> p) {
    _data['profile'] = {...p, 'updated_at': DateTime.now().toUtc().toIso8601String()};
    return _save();
  }

  String get geminiApiKey =>
      (_data['settings'] as Map?)?['gemini_api_key']?.toString() ?? '';

  Future<void> setGeminiApiKey(String key) {
    _data['settings'] = {
      ...Map<String, dynamic>.from(_data['settings'] as Map? ?? {}),
      'gemini_api_key': key.trim(),
    };
    return _save();
  }

  /// Erases everything the app stored on this phone.
  Future<void> deleteAll() async {
    _data = _empty();
    await _pending;
    await _file.delete();
    changes.value++;
  }
}
