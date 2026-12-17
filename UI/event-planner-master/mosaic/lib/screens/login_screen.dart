import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../theme/app_theme.dart';
import '../widgets/privacy_policy_link.dart';

/// Outcome of a sign-up attempt.
enum SignUpOutcome {
  /// A session was created — the user is signed in.
  signedIn,

  /// Supabase "Confirm email" is on: no session until the link is clicked.
  confirmEmail,

  /// The email is already registered (Supabase hides this behind a user with
  /// no identities when email confirmation is on).
  alreadyRegistered,
}

/// The auth calls the login screen needs. Injectable so tests can use a fake.
abstract class LoginAuth {
  Future<void> signIn(String email, String password);
  Future<SignUpOutcome> signUp(String email, String password);
  Future<void> signInAnonymously();
}

/// [LoginAuth] backed by Supabase.
class SupabaseLoginAuth implements LoginAuth {
  const SupabaseLoginAuth();

  GoTrueClient get _auth => Supabase.instance.client.auth;

  @override
  Future<void> signIn(String email, String password) async {
    await _auth.signInWithPassword(email: email, password: password);
  }

  @override
  Future<SignUpOutcome> signUp(String email, String password) async {
    final response = await _auth.signUp(email: email, password: password);
    if (response.session != null) return SignUpOutcome.signedIn;
    final identities = response.user?.identities;
    if (identities != null && identities.isEmpty) {
      return SignUpOutcome.alreadyRegistered;
    }
    return SignUpOutcome.confirmEmail;
  }

  @override
  Future<void> signInAnonymously() async {
    await _auth.signInAnonymously();
  }
}

final _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

/// Maps an auth failure to text a user can act on. Never shows raw errors.
String friendlyAuthError(Object error, {bool guest = false}) {
  if (error is AuthRetryableFetchException ||
      (error is! AuthException && _looksLikeNetworkError(error))) {
    return "Can't connect. Check your internet connection and try again.";
  }
  if (error is! AuthException) {
    return guest
        ? 'Guest access failed. Please try again or sign in with email.'
        : 'Something went wrong. Please try again.';
  }
  final code = error.code ?? '';
  final lower = error.message.toLowerCase();
  if (_looksLikeNetworkError(error.message)) {
    return "Can't connect. Check your internet connection and try again.";
  }
  if (code == 'anonymous_provider_disabled' ||
      lower.contains('anonymous sign-ins are disabled')) {
    return 'Guest access is turned off right now. Please sign up with your email instead.';
  }
  if (code == 'invalid_credentials' || lower.contains('invalid login credentials')) {
    return 'Wrong email or password.';
  }
  if (code == 'email_not_confirmed' || lower.contains('email not confirmed')) {
    return 'Please confirm your email first — check your inbox for the link.';
  }
  if (code == 'user_already_exists' || lower.contains('already registered')) {
    return 'An account with this email already exists. Try signing in.';
  }
  if (code == 'weak_password' || lower.contains('password should be')) {
    return 'That password is too weak. Use at least 6 characters.';
  }
  if (code == 'email_address_invalid' || lower.contains('invalid format') ||
      lower.contains('email address') && lower.contains('invalid')) {
    return 'Enter a valid email address.';
  }
  if (code == 'signup_disabled' || code == 'email_provider_disabled' ||
      lower.contains('signups not allowed')) {
    return 'New sign-ups are turned off right now. Please try again later.';
  }
  if (code.contains('rate_limit') || lower.contains('rate limit') ||
      error.statusCode == '429') {
    return 'Too many attempts. Wait a moment and try again.';
  }
  if (code == 'user_not_found' || lower.contains('user not found')) {
    return 'No account found with this email.';
  }
  return guest
      ? 'Guest access failed. Please try again or sign in with email.'
      : 'Something went wrong. Please try again.';
}

bool _looksLikeNetworkError(Object error) {
  final text = error.toString().toLowerCase();
  return text.contains('socketexception') ||
      text.contains('failed host lookup') ||
      text.contains('clientexception') ||
      text.contains('connection refused') ||
      text.contains('network is unreachable');
}

/// Login screen — email/password sign in, sign up, or guest access.
class LoginScreen extends StatefulWidget {
  final VoidCallback onLoginSuccess;

  /// Injectable for tests; defaults to [SupabaseLoginAuth].
  final LoginAuth? auth;
  const LoginScreen({super.key, required this.onLoginSuccess, this.auth});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;
  bool _loading = false;

  /// Message under the form. Errors are red; [_infoText] (e.g. "check your
  /// email") is shown in the accent colour.
  String? _errorText;
  String? _infoText;

  late final LoginAuth _auth = widget.auth ?? const SupabaseLoginAuth();

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _showError(String text) {
    if (!mounted) return;
    setState(() {
      _errorText = text;
      _infoText = null;
    });
  }

  String? _validate({required bool signUp}) {
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    if (email.isEmpty || password.isEmpty) {
      return signUp
          ? 'Enter an email and password to create an account.'
          : 'Please enter both email and password.';
    }
    if (!_emailPattern.hasMatch(email)) return 'Enter a valid email address.';
    if (signUp && password.length < 6) {
      return 'Password must be at least 6 characters.';
    }
    return null;
  }

  void _startLoading() {
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _errorText = null;
      _infoText = null;
    });
  }

  Future<void> _signIn() async {
    final invalid = _validate(signUp: false);
    if (invalid != null) return _showError(invalid);
    _startLoading();
    try {
      await _auth.signIn(_emailController.text.trim(), _passwordController.text);
      if (mounted) widget.onLoginSuccess();
    } catch (e) {
      debugPrint('Sign in failed: $e');
      _showError(friendlyAuthError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _signUp() async {
    final invalid = _validate(signUp: true);
    if (invalid != null) return _showError(invalid);
    _startLoading();
    final email = _emailController.text.trim();
    try {
      final outcome = await _auth.signUp(email, _passwordController.text);
      if (!mounted) return;
      switch (outcome) {
        case SignUpOutcome.signedIn:
          widget.onLoginSuccess();
        case SignUpOutcome.confirmEmail:
          setState(() {
            _infoText = 'Almost there! We sent a confirmation link to $email. '
                'Open it, then come back and sign in.';
            _errorText = null;
          });
        case SignUpOutcome.alreadyRegistered:
          _showError('An account with this email already exists. Try signing in.');
      }
    } catch (e) {
      debugPrint('Sign up failed: $e');
      _showError(friendlyAuthError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _continueAsGuest() async {
    _startLoading();
    try {
      await _auth.signInAnonymously();
      if (mounted) widget.onLoginSuccess();
    } catch (e) {
      debugPrint('Guest sign in failed: $e');
      _showError(friendlyAuthError(e, guest: true));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Logo
                RichText(
                  text: TextSpan(
                    style: GoogleFonts.outfit(fontSize: 36, fontWeight: FontWeight.w800),
                    children: const [
                      TextSpan(text: 'Car', style: TextStyle(color: AppColors.neonBlue)),
                      TextSpan(text: 'ta', style: TextStyle(color: AppColors.deepBlue)),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Your intelligent event planner',
                  style: GoogleFonts.outfit(color: AppColors.neonBlue, fontSize: 13),
                ),
                const SizedBox(height: 40),

                // Card
                Container(
                  padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: AppColors.surfaceBorder),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Welcome back',
                          style: GoogleFonts.outfit(
                            color: AppColors.textPrimary,
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                            fontStyle: FontStyle.italic,
                          )),
                      const SizedBox(height: 4),
                      Text('Sign in, or create an account below',
                          style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 13)),
                      const SizedBox(height: 24),

                      // Email
                      Text('Email address',
                          style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 12, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 8),
                      _buildTextField(
                        controller: _emailController,
                        hint: 'you@example.com',
                        icon: Icons.mail_outline_rounded,
                        keyboardType: TextInputType.emailAddress,
                      ),
                      const SizedBox(height: 20),

                      // Password
                      Text('Password',
                          style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 12, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 8),
                      _buildTextField(
                        controller: _passwordController,
                        hint: '••••••••',
                        icon: Icons.lock_outline_rounded,
                        obscure: _obscurePassword,
                        suffix: IconButton(
                          tooltip: _obscurePassword ? 'Show password' : 'Hide password',
                          icon: Icon(
                            _obscurePassword ? Icons.visibility_off_rounded : Icons.visibility_rounded,
                            color: AppColors.textSecondary,
                            size: 20,
                          ),
                          onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                        ),
                      ),
                      if (_errorText != null || _infoText != null) ...[
                        const SizedBox(height: 12),
                        Semantics(
                          liveRegion: true,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                _errorText != null
                                    ? Icons.error_outline_rounded
                                    : Icons.mark_email_unread_outlined,
                                size: 16,
                                color: _errorText != null
                                    ? AppColors.statusCancelled
                                    : AppColors.neonBlue,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(_errorText ?? _infoText!,
                                    key: const ValueKey('login-message'),
                                    style: GoogleFonts.outfit(
                                        color: _errorText != null
                                            ? AppColors.statusCancelled
                                            : AppColors.neonBlue,
                                        fontSize: 12,
                                        height: 1.4)),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 28),

                      // Sign In button
                      ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: double.infinity, minHeight: 50),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              colors: [Color(0xFF00D4FF), Color(0xFF7B2FFF)],
                            ),
                            borderRadius: BorderRadius.circular(14),
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0xFF00D4FF).withValues(alpha: 0.3),
                                blurRadius: 12,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: ElevatedButton(
                            onPressed: _loading ? null : _signIn,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.transparent,
                              shadowColor: Colors.transparent,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                            ),
                            child: _loading
                                ? const SizedBox(
                                    width: 22, height: 22,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                : Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Flexible(
                                        child: Text('Sign In',
                                            overflow: TextOverflow.ellipsis,
                                            style: GoogleFonts.outfit(
                                              color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
                                      ),
                                      const SizedBox(width: 8),
                                      const Icon(Icons.arrow_forward_rounded, color: Colors.white, size: 20),
                                    ],
                                  ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),

                // Create account link (Wrap, so large accessibility font sizes don't overflow)
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text("Don't have an account? ",
                        style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 13)),
                    TextButton(
                      onPressed: _loading ? null : _signUp,
                      style: TextButton.styleFrom(
                        minimumSize: const Size(48, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      child: Text('Create account',
                          style: GoogleFonts.outfit(
                            color: AppColors.neonBlue,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            decoration: TextDecoration.underline,
                            decorationColor: AppColors.neonBlue,
                          )),
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                // Divider
                Row(children: [
                  Expanded(child: Container(height: 1, color: AppColors.surfaceBorder)),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text('or', style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 12)),
                  ),
                  Expanded(child: Container(height: 1, color: AppColors.surfaceBorder)),
                ]),
                const SizedBox(height: 20),

                // Guest button
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: double.infinity, minHeight: 48),
                  child: OutlinedButton.icon(
                    onPressed: _loading ? null : _continueAsGuest,
                    icon: const Icon(Icons.person_outline_rounded, color: AppColors.textSecondary),
                    label: Text('Continue as Guest',
                        textAlign: TextAlign.center,
                        style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 14)),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: AppColors.surfaceBorder),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Center(child: PrivacyPolicyLink()),
                const SizedBox(height: 32),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    bool obscure = false,
    Widget? suffix,
    TextInputType? keyboardType,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      keyboardType: keyboardType,
      style: GoogleFonts.outfit(color: AppColors.textPrimary, fontSize: 15),
      cursorColor: AppColors.neonBlue,
      decoration: InputDecoration(
        prefixIcon: Icon(icon, color: AppColors.textSecondary, size: 20),
        suffixIcon: suffix,
        hintText: hint,
        hintStyle: GoogleFonts.outfit(color: AppColors.textSecondary.withValues(alpha: 0.5)),
        filled: true,
        fillColor: AppColors.background,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.surfaceBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.surfaceBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.neonBlue, width: 1.5),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      ),
    );
  }
}
