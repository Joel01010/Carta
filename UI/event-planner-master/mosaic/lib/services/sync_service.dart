import 'dart:async';
import 'package:powersync/powersync.dart' as ps;
import '../core/powersync_connector.dart';

/// Sync status enum representing local-first PowerSync states.
enum SyncStatus { syncing, synced, offline }

/// Maps a PowerSync status to the three states the UI shows.
///
/// - connecting, or transferring data, or connected but never fully synced
///   → [SyncStatus.syncing]
/// - connected and idle → [SyncStatus.synced]
/// - otherwise (no connection, or the last upload/download failed)
///   → [SyncStatus.offline]; locally synced plans stay readable.
SyncStatus mapPowerSyncStatus(ps.SyncStatus status) => mapSyncState(
      connected: status.connected,
      connecting: status.connecting,
      downloading: status.downloading,
      uploading: status.uploading,
      hasSynced: status.hasSynced,
    );

/// See [mapPowerSyncStatus].
SyncStatus mapSyncState({
  bool connected = false,
  bool connecting = false,
  bool downloading = false,
  bool uploading = false,
  bool? hasSynced,
}) {
  if (connected) {
    if (downloading || uploading || hasSynced != true) return SyncStatus.syncing;
    return SyncStatus.synced;
  }
  if (connecting) return SyncStatus.syncing;
  return SyncStatus.offline;
}

/// Sync service — listens to real PowerSync status when available,
/// falls back to a timer when PowerSync isn't initialized.
class SyncService {
  SyncService._();
  static final SyncService instance = SyncService._();

  final _statusController = StreamController<SyncStatus>.broadcast();
  SyncStatus _current = SyncStatus.syncing;
  Timer? _initTimer;
  StreamSubscription? _psSubscription;

  Stream<SyncStatus> get statusStream => _statusController.stream;
  SyncStatus get currentStatus => _current;

  /// Call at app startup. Safe to call again (e.g. when the home screen is
  /// rebuilt after sign-in): the previous listener is replaced, not leaked.
  void init() {
    _initTimer?.cancel();
    _psSubscription?.cancel();
    _psSubscription = null;

    if (!isPowerSyncReady) {
      // PowerSync not available: screens read Supabase directly, so there is
      // no local sync state. `synced` hides the indicator (no fake spinner).
      _emit(SyncStatus.synced);
      return;
    }

    try {
      _emit(mapPowerSyncStatus(powersyncDatabase.currentStatus));
      _psSubscription = powersyncDatabase.statusStream.listen((status) {
        _emit(mapPowerSyncStatus(status));
      });
    } catch (_) {
      _initTimer = Timer(const Duration(seconds: 2), () {
        _emit(SyncStatus.synced);
      });
    }
  }

  void _emit(SyncStatus status) {
    _current = status;
    if (!_statusController.isClosed) {
      _statusController.add(status);
    }
  }

  void dispose() {
    _initTimer?.cancel();
    _psSubscription?.cancel();
    _statusController.close();
  }
}
