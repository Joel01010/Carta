import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/powersync_connector.dart';
import 'carta_api_service.dart';

/// Account-level actions used by the settings screen: who is signed in,
/// sign out, and permanent account deletion.
///
/// Injectable so widget tests can supply a fake instead of hitting the network.
class AccountService {
  AccountService({CartaApiService? api}) : _api = api ?? CartaApiService.instance;

  final CartaApiService _api;

  User? get _user {
    try {
      return Supabase.instance.client.auth.currentUser;
    } catch (_) {
      return null; // Supabase not initialised
    }
  }

  /// Signed-in email, or null for guests / anonymous users.
  String? get email {
    final user = _user;
    if (user == null || user.isAnonymous) return null;
    final email = user.email;
    return (email == null || email.isEmpty) ? null : email;
  }

  /// True for anonymous ("Continue as Guest") sessions.
  bool get isGuest => email == null;

  /// Deletes all of the user's server-side data and their auth user, then
  /// signs out locally and wipes the local PowerSync database.
  Future<void> deleteAccount() async {
    await _api.deleteAccount();
    await signOut();
  }

  /// Signs out locally and clears all locally synced data.
  Future<void> signOut() async {
    try {
      await clearPowerSyncData();
    } catch (e) {
      debugPrint('AccountService: clearing local data failed: $e');
    }
    try {
      await Supabase.instance.client.auth.signOut();
    } catch (e) {
      // The local session is removed before the network call, so a failure
      // here (e.g. offline, or the user was already deleted) is safe to ignore.
      debugPrint('AccountService: signOut error: $e');
    }
  }
}
