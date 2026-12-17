import 'package:powersync/powersync.dart';
import 'package:path_provider/path_provider.dart';
import 'app_config.dart';
import 'powersync_schema.dart';
import 'supabase_connector.dart';

/// Global PowerSync database instance — nullable to prevent LateInitializationError.
PowerSyncDatabase? _powersyncDb;

/// Access the PowerSync database. Throws if not yet initialized.
PowerSyncDatabase get powersyncDatabase {
  if (_powersyncDb == null) {
    throw StateError('PowerSync not initialized — use isPowerSyncReady check first');
  }
  return _powersyncDb!;
}

/// Whether PowerSync has been successfully initialized.
bool get isPowerSyncReady => _powersyncDb != null;

/// Whether the local database holds a complete copy of the user's data
/// (at least one full sync has finished, now or in an earlier session).
/// Until then screens read from Supabase REST so a fresh or misconfigured
/// sync never shows an empty plan list.
bool get hasPowerSyncData =>
    _powersyncDb != null && (_powersyncDb!.currentStatus.hasSynced ?? false);

/// Initialise PowerSync + connect it to Supabase for sync.
///
/// Call this once in main() before runApp(). Wrapped in try/catch so
/// the app continues without sync if PowerSync setup fails.
Future<void> initPowerSync() async {
  // Without a PowerSync endpoint nothing would ever sync; leave the database
  // uninitialised so screens use the Supabase REST fallback instead of an
  // empty local copy.
  if (AppConfig.powersyncUrl.isEmpty) return;
  try {
    final dir = await getApplicationSupportDirectory();
    final path = '${dir.path}/carta.db';

    _powersyncDb = PowerSyncDatabase(
      schema: schema,
      path: path,
    );

    await _powersyncDb!.initialize();

    // Connect using Supabase auth credentials
    final connector = SupabaseConnector(_powersyncDb!);
    await _powersyncDb!.connect(connector: connector);
  } catch (e) {
    _powersyncDb = null;
    // ignore — app works without PowerSync, screens fall back to Supabase REST
  }
}

/// True after [clearPowerSyncData] until [reconnectPowerSyncIfNeeded] runs.
bool _needsReconnect = false;

/// Disconnect from the sync service and wipe all locally synced data.
///
/// Call on sign-out and after account deletion so the next user on this
/// device never sees the previous user's itineraries.
Future<void> clearPowerSyncData() async {
  final db = _powersyncDb;
  if (db == null) return;
  await db.disconnectAndClear();
  _needsReconnect = true;
}

/// Re-establish sync after a previous [clearPowerSyncData] (e.g. on next login).
Future<void> reconnectPowerSyncIfNeeded() async {
  final db = _powersyncDb;
  if (db == null || !_needsReconnect) return;
  _needsReconnect = false;
  try {
    await db.connect(connector: SupabaseConnector(db));
  } catch (_) {
    // ignore — app works without PowerSync
  }
}
