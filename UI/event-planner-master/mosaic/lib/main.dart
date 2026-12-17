import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'theme/app_theme.dart';
import 'core/supabase_connector.dart';
import 'core/powersync_connector.dart';
import 'core/app_config.dart';
import 'screens/home_screen.dart';
import 'screens/plan_screen.dart';
import 'screens/wallet_screen.dart';
import 'screens/onboarding_screen.dart';
import 'screens/login_screen.dart';
import 'services/account_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Fonts ship inside the app (assets/google_fonts), so the release build never
  // fetches them from Google's servers: works offline and sends no extra data.
  GoogleFonts.config.allowRuntimeFetching = false;
  LicenseRegistry.addLicense(() async* {
    final license = await rootBundle.loadString('assets/google_fonts/OFL.txt');
    yield LicenseEntryWithLineBreaks(['google_fonts'], license);
  });
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Colors.black,
    ),
  );

  // Load environment variables from assets/.env
  try {
    await dotenv.load(fileName: "assets/.env");
  } catch (e) {
    debugPrint('dotenv load failed (using defaults): $e');
  }

  final backendError = AppConfig.backendConfigError;
  if (backendError != null) {
    debugPrint('ERROR: invalid backend configuration: $backendError');
  }

  // Initialise Supabase (required for auth)
  if (AppConfig.supabaseUrl.isNotEmpty &&
      AppConfig.supabaseAnonKey.isNotEmpty) {
    try {
      await initSupabase();
    } catch (e) {
      debugPrint('Supabase init error: $e');
    }
  }

  // Initialise PowerSync (optional — app works without it)
  try {
    await initPowerSync();
  } catch (e) {
    debugPrint('PowerSync init error (continuing without sync): $e');
  }

  runApp(const CartaApp());
}

class CartaApp extends StatelessWidget {
  const CartaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Carta',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark,
      // Release builds without an https BACKEND_URL show an explicit error
      // instead of silently talking to the emulator address.
      home: AppConfig.backendConfigError != null
          ? const _ConfigErrorScreen()
          : const _AuthGate(),
    );
  }
}

/// Where the auth gate should send the user.
enum AuthStep { login, onboarding, main, offline }

/// Decides login vs onboarding vs main.
///
/// The profile row in `user_profiles` is the source of truth for "onboarding
/// done". When it can't be fetched (offline, Supabase down) we fall back to
/// the PowerSync local copy and to the `carta_onboarded` flag stored in the
/// user's auth metadata (persisted with the session, so it survives restarts
/// without a network). A transient failure never sends a signed-in user back
/// to the login screen — that would make guests lose their account.
///
/// Pure and injectable so it can be unit tested.
Future<AuthStep> decideAuthStep({
  required String? userId,
  required Future<bool> Function(String userId) remoteHasProfile,
  required Future<bool> Function(String userId) localHasProfile,
  required bool metadataOnboarded,
}) async {
  if (userId == null) return AuthStep.login;
  try {
    final hasProfile = await remoteHasProfile(userId);
    return hasProfile ? AuthStep.main : AuthStep.onboarding;
  } catch (e) {
    debugPrint('Profile check failed, using offline fallbacks: $e');
  }
  if (metadataOnboarded) return AuthStep.main;
  try {
    if (await localHasProfile(userId)) return AuthStep.main;
  } catch (e) {
    debugPrint('Local profile check failed: $e');
  }
  return AuthStep.offline;
}

String? _safeCurrentUserId() {
  try {
    return currentUserId;
  } catch (_) {
    return null; // Supabase not initialised (e.g. missing .env)
  }
}

bool _metadataOnboarded() {
  try {
    return supabase
            .auth.currentUser?.userMetadata?[AppConfig.onboardedMetadataKey] ==
        true;
  } catch (_) {
    return false;
  }
}

Future<bool> _remoteHasProfile(String userId) async {
  final profile = await supabase
      .from('user_profiles')
      .select('id')
      .eq('user_id', userId)
      .maybeSingle()
      .timeout(const Duration(seconds: 10));
  return profile != null;
}

Future<bool> _localHasProfile(String userId) async {
  if (!isPowerSyncReady) return false;
  final row = await powersyncDatabase.getOptional(
      'SELECT id FROM user_profiles WHERE user_id = ? LIMIT 1', [userId]);
  return row != null;
}

/// Auth gate — routes user through login → onboarding → main shell.
///
/// Flow:
///   1. No Supabase session → LoginScreen
///   2. Session exists but no profile → OnboardingScreen
///   3. Session + profile → MainShell
///   4. Session, but the profile can't be checked and there is no offline
///      evidence of onboarding → retry screen
class _AuthGate extends StatefulWidget {
  const _AuthGate();

  @override
  State<_AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<_AuthGate> {
  bool _ready = false;
  AuthStep _step = AuthStep.login;
  StreamSubscription<AuthState>? _authSub;

  @override
  void initState() {
    super.initState();
    _listenForSignOut();
    _checkAuth();
  }

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }

  /// Return to the login screen whenever the session ends (sign out from
  /// settings, account deletion, or an expired refresh token).
  void _listenForSignOut() {
    try {
      _authSub = supabase.auth.onAuthStateChange.listen((data) {
        if (data.event == AuthChangeEvent.signedOut && mounted) {
          // Drop any screens pushed on top of the shell (settings, map…).
          Navigator.maybeOf(context)?.popUntil((route) => route.isFirst);
          setState(() {
            _ready = true;
            _step = AuthStep.login;
          });
        }
      }, onError: (Object e) => debugPrint('Auth state error: $e'));
    } catch (e) {
      debugPrint('Auth state listener unavailable: $e');
    }
  }

  Future<void> _checkAuth() async {
    final step = await decideAuthStep(
      userId: _safeCurrentUserId(),
      remoteHasProfile: _remoteHasProfile,
      localHasProfile: _localHasProfile,
      metadataOnboarded: _metadataOnboarded(),
    );
    if (!mounted) return;
    setState(() {
      _ready = true;
      _step = step;
    });
  }

  void _retry() {
    setState(() => _ready = false);
    _checkAuth();
  }

  void _onLoginSuccess() {
    // After login, re-check to decide onboarding vs main
    setState(() => _ready = false);
    reconnectPowerSyncIfNeeded();
    _checkAuth();
  }

  void _onOnboardingComplete() {
    setState(() => _step = AuthStep.main);
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Scaffold(
        backgroundColor: AppColors.background,
        body:
            Center(child: CircularProgressIndicator(color: AppColors.neonBlue)),
      );
    }

    switch (_step) {
      case AuthStep.login:
        return LoginScreen(onLoginSuccess: _onLoginSuccess);
      case AuthStep.onboarding:
        return OnboardingScreen(onComplete: _onOnboardingComplete);
      case AuthStep.main:
        return const MainShell();
      case AuthStep.offline:
        return ConnectionErrorScreen(
          onRetry: _retry,
          onSignOut: () => AccountService().signOut(),
        );
    }
  }
}

/// Shown when a signed-in user's profile can't be checked (no connection)
/// and there is no offline record that onboarding was completed.
class ConnectionErrorScreen extends StatelessWidget {
  const ConnectionErrorScreen(
      {super.key, required this.onRetry, this.onSignOut});

  final VoidCallback onRetry;
  final VoidCallback? onSignOut;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.wifi_off_rounded,
                  color: AppColors.textSecondary, size: 48),
              const SizedBox(height: 16),
              Text('No connection',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.outfit(
                      color: AppColors.textPrimary,
                      fontSize: 20,
                      fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              Text(
                'Carta needs an internet connection to finish setting up your profile. '
                'Check your connection and try again.',
                textAlign: TextAlign.center,
                style: GoogleFonts.outfit(
                    color: AppColors.textSecondary, fontSize: 13, height: 1.5),
              ),
              const SizedBox(height: 24),
              ElevatedButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded),
                label: Text('Try again',
                    style: GoogleFonts.outfit(fontWeight: FontWeight.w600)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.neonBlue,
                  foregroundColor: Colors.black,
                  minimumSize: const Size(160, 48),
                ),
              ),
              if (onSignOut != null) ...[
                const SizedBox(height: 8),
                TextButton(
                  onPressed: onSignOut,
                  child: Text('Sign out',
                      style:
                          GoogleFonts.outfit(color: AppColors.textSecondary)),
                ),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

/// Shown instead of the app when a release build has no valid https BACKEND_URL.
class _ConfigErrorScreen extends StatelessWidget {
  const _ConfigErrorScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.cloud_off_rounded,
                  color: AppColors.statusCancelled, size: 48),
              const SizedBox(height: 16),
              Text('Carta can\'t connect',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.outfit(
                      color: AppColors.textPrimary,
                      fontSize: 20,
                      fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              Text(
                'This version of the app is not configured correctly. '
                'Please update Carta from the Play Store or try again later.',
                textAlign: TextAlign.center,
                style: GoogleFonts.outfit(
                    color: AppColors.textSecondary, fontSize: 13, height: 1.5),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Bottom-nav tab shell with Chat, Plan, Wallet tabs.
class MainShell extends StatefulWidget {
  const MainShell(
      {super.key, this.screens = _defaultScreens, this.initialTab = 0});

  static const _defaultScreens = <Widget>[
    HomeScreen(),
    PlanScreen(),
    WalletScreen(),
  ];

  /// The Chat, My Plan and Wallet tabs, in that order. Injectable for tests and
  /// the store screenshot generator (tool/store_screenshots).
  final List<Widget> screens;
  final int initialTab;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  late int _tab = widget.initialTab;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(index: _tab, children: widget.screens),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: AppColors.surface,
          border:
              Border(top: BorderSide(color: AppColors.surfaceBorder, width: 1)),
        ),
        child: BottomNavigationBar(
          currentIndex: _tab,
          onTap: (i) => setState(() => _tab = i),
          backgroundColor: AppColors.surface,
          selectedItemColor: AppColors.neonBlue,
          unselectedItemColor: AppColors.textSecondary,
          type: BottomNavigationBarType.fixed,
          selectedLabelStyle:
              const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
          unselectedLabelStyle: const TextStyle(fontSize: 11),
          items: const [
            BottomNavigationBarItem(
                icon: Icon(Icons.chat_bubble_rounded), label: 'Chat'),
            BottomNavigationBarItem(
                icon: Icon(Icons.map_rounded), label: 'My Plan'),
            BottomNavigationBarItem(
                icon: Icon(Icons.account_balance_wallet_rounded),
                label: 'Wallet'),
          ],
        ),
      ),
    );
  }
}
