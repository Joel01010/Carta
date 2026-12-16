import 'dart:async';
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

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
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
  if (AppConfig.supabaseUrl.isNotEmpty && AppConfig.supabaseAnonKey.isNotEmpty) {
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

/// Auth gate — routes user through login → onboarding → main shell.
///
/// Flow:
///   1. No Supabase session → LoginScreen
///   2. Session exists but no profile → OnboardingScreen
///   3. Session + profile → MainShell
class _AuthGate extends StatefulWidget {
  const _AuthGate();

  @override
  State<_AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<_AuthGate> {
  bool _ready = false;
  _AuthStep _step = _AuthStep.login;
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
          setState(() {
            _ready = true;
            _step = _AuthStep.login;
          });
        }
      }, onError: (Object e) => debugPrint('Auth state error: $e'));
    } catch (e) {
      debugPrint('Auth state listener unavailable: $e');
    }
  }

  Future<void> _checkAuth() async {
    try {
      final userId = currentUserId;

      if (userId == null) {
        // Not signed in → login screen
        if (mounted) {
          setState(() {
            _ready = true;
            _step = _AuthStep.login;
          });
        }
        return;
      }

      // Signed in — check if user has a profile
      final profile = await supabase
          .from('user_profiles')
          .select('id')
          .eq('user_id', userId)
          .maybeSingle();

      if (mounted) {
        setState(() {
          _ready = true;
          _step = profile != null ? _AuthStep.main : _AuthStep.onboarding;
        });
      }
    } catch (e) {
      // If profile check or initialization fails, default to login to prevent infinite loading
      debugPrint('Auth check error: $e');
      if (mounted) {
        setState(() {
          _ready = true;
          _step = _AuthStep.login;
        });
      }
    }
  }

  void _onLoginSuccess() {
    // After login, re-check to decide onboarding vs main
    setState(() => _ready = false);
    reconnectPowerSyncIfNeeded();
    _checkAuth();
  }

  void _onOnboardingComplete() {
    setState(() => _step = _AuthStep.main);
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Scaffold(
        backgroundColor: AppColors.background,
        body: Center(child: CircularProgressIndicator(color: AppColors.neonBlue)),
      );
    }

    switch (_step) {
      case _AuthStep.login:
        return LoginScreen(onLoginSuccess: _onLoginSuccess);
      case _AuthStep.onboarding:
        return OnboardingScreen(onComplete: _onOnboardingComplete);
      case _AuthStep.main:
        return const _MainShell();
    }
  }
}

enum _AuthStep { login, onboarding, main }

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
              const Icon(Icons.cloud_off_rounded, color: AppColors.statusCancelled, size: 48),
              const SizedBox(height: 16),
              Text('Carta can\'t connect',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.outfit(
                      color: AppColors.textPrimary, fontSize: 20, fontWeight: FontWeight.w700)),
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
class _MainShell extends StatefulWidget {
  const _MainShell();

  @override
  State<_MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<_MainShell> {
  int _tab = 0;

  static const _screens = [
    HomeScreen(),
    PlanScreen(),
    WalletScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(index: _tab, children: _screens),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: AppColors.surface,
          border: Border(top: BorderSide(color: AppColors.surfaceBorder, width: 1)),
        ),
        child: BottomNavigationBar(
          currentIndex: _tab,
          onTap: (i) => setState(() => _tab = i),
          backgroundColor: AppColors.surface,
          selectedItemColor: AppColors.neonBlue,
          unselectedItemColor: AppColors.textSecondary,
          type: BottomNavigationBarType.fixed,
          selectedLabelStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
          unselectedLabelStyle: const TextStyle(fontSize: 11),
          items: const [
            BottomNavigationBarItem(icon: Icon(Icons.chat_bubble_rounded), label: 'Chat'),
            BottomNavigationBarItem(icon: Icon(Icons.map_rounded), label: 'My Plan'),
            BottomNavigationBarItem(icon: Icon(Icons.account_balance_wallet_rounded), label: 'Wallet'),
          ],
        ),
      ),
    );
  }
}
