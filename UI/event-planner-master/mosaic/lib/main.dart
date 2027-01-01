import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'theme/app_theme.dart';
import 'screens/home_screen.dart';
import 'screens/plan_screen.dart';
import 'screens/wallet_screen.dart';
import 'screens/onboarding_screen.dart';
import 'services/local_store.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Colors.black,
    ),
  );
  // Everything lives on the phone: load it before the first frame.
  await LocalStore.instance.load();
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
      home: const _StartGate(),
    );
  }
}

/// Onboarding the first time (no profile saved on this phone), then the app.
/// Deleting all data in Settings brings the user back to onboarding.
class _StartGate extends StatefulWidget {
  const _StartGate();

  @override
  State<_StartGate> createState() => _StartGateState();
}

class _StartGateState extends State<_StartGate> {
  LocalStore get _store => LocalStore.instance;

  @override
  void initState() {
    super.initState();
    _store.changes.addListener(_onChange);
  }

  @override
  void dispose() {
    _store.changes.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    if (!mounted) return;
    if (!_store.hasProfile) {
      // Data was erased: drop any screens pushed on top (settings, map…).
      Navigator.maybeOf(context)?.popUntil((route) => route.isFirst);
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (!_store.hasProfile) {
      return OnboardingScreen(onComplete: () => setState(() {}));
    }
    return const _MainShell();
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
