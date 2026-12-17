import 'package:flutter/foundation.dart';
import 'package:powersync/powersync.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app_config.dart';

/// Global Supabase client — used for auth and write operations only.
SupabaseClient get supabase => Supabase.instance.client;

/// Initialise Supabase Flutter SDK.
///
/// Call this once in main() before initPowerSync().
Future<void> initSupabase() async {
  await Supabase.initialize(
    url: AppConfig.supabaseUrl,
    anonKey: AppConfig.supabaseAnonKey,
  );
}

/// Sign in with email/password.
Future<AuthResponse> signInWithEmail(String email, String password) {
  return supabase.auth.signInWithPassword(email: email, password: password);
}

/// Sign up with email/password.
Future<AuthResponse> signUpWithEmail(String email, String password) {
  return supabase.auth.signUp(email: email, password: password);
}

/// Sign out.
Future<void> signOut() => supabase.auth.signOut();

/// Get current user id or null.
String? get currentUserId => supabase.auth.currentUser?.id;

// ─── PowerSync Connector ─────────────────────────────────────────────────

/// Postgres / PostgREST error codes that retrying can never fix: data
/// exceptions (22xxx), constraint violations (23xxx), RLS / privilege
/// failures (42501), unknown columns/tables (42703, 42P01) and PostgREST
/// request errors (PGRSTxxx). Uploads failing with these are discarded so
/// they don't block the upload queue forever; anything else (network,
/// 5xx, auth refresh) is rethrown so PowerSync retries later.
bool isFatalUploadError(String? code) {
  if (code == null || code.isEmpty) return false;
  return code.startsWith('22') ||
      code.startsWith('23') ||
      code == '42501' ||
      code == '42703' ||
      code == '42P01' ||
      code.startsWith('PGRST');
}

/// Implements the PowerSync connector interface for Supabase.
class SupabaseConnector extends PowerSyncBackendConnector {
  final PowerSyncDatabase db;

  SupabaseConnector(this.db);

  @override
  Future<PowerSyncCredentials?> fetchCredentials() async {
    var session = supabase.auth.currentSession;
    if (session == null) return null;

    // PowerSync rejects expired JWTs; refresh before handing the token over.
    if (session.isExpired) {
      try {
        session = (await supabase.auth.refreshSession()).session;
      } catch (e) {
        debugPrint('SupabaseConnector: session refresh failed: $e');
        return null;
      }
      if (session == null) return null;
    }

    final expiresAt = session.expiresAt;
    return PowerSyncCredentials(
      endpoint: AppConfig.powersyncUrl,
      token: session.accessToken,
      userId: session.user.id,
      expiresAt: expiresAt == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(expiresAt * 1000),
    );
  }

  @override
  Future<void> uploadData(PowerSyncDatabase database) async {
    final tx = await database.getNextCrudTransaction();
    if (tx == null) return;

    for (final op in tx.crud) {
      final table = supabase.from(op.table);
      try {
        switch (op.op) {
          case UpdateType.put:
            final data = Map<String, dynamic>.from(op.opData ?? const {});
            data['id'] = op.id;
            await table.upsert(data);
            break;
          case UpdateType.patch:
            final data = Map<String, dynamic>.from(op.opData ?? const {});
            if (data.isEmpty) break;
            await table.update(data).eq('id', op.id);
            break;
          case UpdateType.delete:
            await table.delete().eq('id', op.id);
            break;
        }
      } on PostgrestException catch (e) {
        if (!isFatalUploadError(e.code)) rethrow;
        // Discard this op; the next sync checkpoint restores the server's
        // version of the row locally.
        debugPrint('SupabaseConnector: discarding ${op.op.name} on ${op.table}/${op.id}: '
            '${e.code} ${e.message}');
      }
    }

    await tx.complete();
  }
}
