import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../services/account_service.dart';
import '../services/carta_api_service.dart';
import '../theme/app_theme.dart';
import '../widgets/privacy_policy_link.dart';

/// Settings / account screen: signed-in identity, privacy policy,
/// sign out and permanent account deletion.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.account});

  /// Injectable for tests; defaults to a real [AccountService].
  final AccountService? account;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final AccountService _account = widget.account ?? AccountService();
  bool _busy = false;

  /// After signing out / deleting, return to the root route; the auth gate
  /// in main.dart then shows the login screen.
  void _returnToLogin() {
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  void _showSnackbar(ScaffoldMessengerState? messenger, String msg) {
    messenger?.showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: AppColors.surface,
      behavior: SnackBarBehavior.floating,
    ));
  }

  Future<void> _signOut() async {
    if (_account.isGuest) {
      // A guest session can't be signed back into: warn before losing it.
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (_) => const GuestSignOutDialog(),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() => _busy = true);
    await _account.signOut();
    if (!mounted) return;
    setState(() => _busy = false);
    _returnToLogin();
  }

  Future<void> _confirmAndDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => DeleteAccountDialog(isGuest: _account.isGuest),
    );
    if (confirmed != true || !mounted) return;

    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _busy = true);
    try {
      await _account.deleteAccount();
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnackbar(messenger, 'Your account and data have been deleted.');
      _returnToLogin();
    } on CartaApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnackbar(
        messenger,
        e.isAuthError ? e.message : 'Couldn\'t delete your account. ${e.message}',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnackbar(messenger, 'Couldn\'t delete your account. Please try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final email = _account.email;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        iconTheme: const IconThemeData(color: AppColors.textPrimary),
        title: Text('Settings',
            style: GoogleFonts.outfit(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w700,
              fontSize: 18,
            )),
      ),
      body: PopScope(
        canPop: !_busy,
        child: AbsorbPointer(
        absorbing: _busy,
        child: Stack(children: [
          ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _Section(children: [
                ListTile(
                  leading: const Icon(Icons.person_rounded, color: AppColors.neonBlue),
                  title: Text(email ?? 'Guest',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.outfit(
                          color: AppColors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w600)),
                  subtitle: Text(
                      email == null ? 'Using Carta without an account' : 'Signed in',
                      style: GoogleFonts.outfit(
                          color: AppColors.textSecondary, fontSize: 12)),
                ),
              ]),
              const SizedBox(height: 16),
              _Section(children: [
                _ActionTile(
                  icon: Icons.privacy_tip_outlined,
                  label: 'Privacy policy',
                  trailing: const Icon(Icons.open_in_new_rounded,
                      size: 18, color: AppColors.textSecondary),
                  onTap: () => openPrivacyPolicy(context),
                ),
                const Divider(height: 1, color: AppColors.surfaceBorder),
                _ActionTile(
                  icon: Icons.logout_rounded,
                  label: 'Sign out',
                  onTap: _signOut,
                ),
              ]),
              const SizedBox(height: 16),
              _Section(children: [
                _ActionTile(
                  icon: Icons.delete_forever_rounded,
                  label: email == null ? 'Delete my data' : 'Delete account',
                  color: AppColors.statusCancelled,
                  onTap: _confirmAndDelete,
                ),
              ]),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                child: Text(
                  'Permanently removes your profile, plans, ratings and preferences.',
                  style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 12),
                ),
              ),
            ],
          ),
          if (_busy)
            Container(
              color: Colors.black54,
              alignment: Alignment.center,
              child: const CircularProgressIndicator(color: AppColors.neonBlue),
            ),
        ]),
      ),
      ),
    );
  }
}

/// Warns a guest that signing out loses access to their guest data.
/// Pops `true` to sign out anyway.
class GuestSignOutDialog extends StatelessWidget {
  const GuestSignOutDialog({super.key});

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: AppColors.surfaceBorder),
      ),
      title: Text('Sign out of guest mode?',
          style: GoogleFonts.outfit(
              color: AppColors.textPrimary, fontSize: 18, fontWeight: FontWeight.w700)),
      content: SingleChildScrollView(
        child: Text(
          "Guest sessions can't be signed back into. You'll lose access to the "
          'plans and preferences saved in this guest session.',
          style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 13, height: 1.5),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text('Cancel', style: GoogleFonts.outfit(color: AppColors.textSecondary)),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text('Sign out',
              style: GoogleFonts.outfit(
                  color: AppColors.statusCancelled, fontWeight: FontWeight.w700)),
        ),
      ],
    );
  }
}

/// Confirmation dialog for permanent account deletion. Pops `true` to confirm.
class DeleteAccountDialog extends StatelessWidget {
  const DeleteAccountDialog({super.key, this.isGuest = false});

  final bool isGuest;

  @override
  Widget build(BuildContext context) {
    final body = GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 13, height: 1.5);
    return AlertDialog(
      backgroundColor: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: AppColors.surfaceBorder),
      ),
      title: Text(isGuest ? 'Delete your data?' : 'Delete your account?',
          style: GoogleFonts.outfit(
              color: AppColors.textPrimary, fontSize: 18, fontWeight: FontWeight.w700)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('This permanently deletes:', style: body),
            const SizedBox(height: 6),
            Text(
              '• Your ${isGuest ? 'guest' : 'Carta'} account and sign-in\n'
              '• Your profile and preferences\n'
              '• All saved plans, stops and ratings\n'
              '• Data stored on this device',
              style: body,
            ),
            const SizedBox(height: 12),
            Text('This can\'t be undone.',
                style: GoogleFonts.outfit(
                    color: AppColors.statusCancelled,
                    fontSize: 13,
                    fontWeight: FontWeight.w700)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text('Cancel', style: GoogleFonts.outfit(color: AppColors.textSecondary)),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text('Delete permanently',
              style: GoogleFonts.outfit(
                  color: AppColors.statusCancelled, fontWeight: FontWeight.w700)),
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.surfaceBorder),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(children: children),
      ),
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.icon,
    required this.label,
    required this.onTap,
    this.color = AppColors.textPrimary,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color color;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon, color: color == AppColors.textPrimary ? AppColors.neonBlue : color),
      title: Text(label,
          style: GoogleFonts.outfit(color: color, fontSize: 15, fontWeight: FontWeight.w500)),
      trailing: trailing,
      onTap: onTap,
    );
  }
}
