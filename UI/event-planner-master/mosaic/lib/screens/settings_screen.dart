import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../services/local_store.dart';
import '../theme/app_theme.dart';
import '../widgets/gemini_key_field.dart';
import '../widgets/privacy_policy_link.dart';

/// Settings: the Gemini API key, privacy policy, and erasing all data on
/// this phone (the standalone app has no account).
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.store});

  /// Injectable for tests; defaults to [LocalStore.instance].
  final LocalStore? store;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  LocalStore get _store => widget.store ?? LocalStore.instance;
  late final _keyController = TextEditingController(text: _store.geminiApiKey);
  bool _busy = false;

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  void _showSnackbar(ScaffoldMessengerState? messenger, String msg) {
    messenger?.showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: AppColors.surface,
      behavior: SnackBarBehavior.floating,
    ));
  }

  Future<void> _saveKey() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    FocusScope.of(context).unfocus();
    final key = _keyController.text.trim();
    await _store.setGeminiApiKey(key);
    _showSnackbar(messenger, key.isEmpty ? 'API key removed.' : 'API key saved.');
  }

  Future<void> _confirmAndDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => const DeleteAccountDialog(),
    );
    if (confirmed != true || !mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final navigator = Navigator.of(context);
    setState(() => _busy = true);
    try {
      await _store.deleteAll();
      if (mounted) {
        setState(() => _busy = false);
        _keyController.clear();
      }
      _showSnackbar(messenger, 'All your Carta data was deleted from this phone.');
      navigator.popUntil((route) => route.isFirst);
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnackbar(messenger, "Couldn't delete your data. Please try again.");
    }
  }

  @override
  Widget build(BuildContext context) {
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
                Text('Gemini API key',
                    style: GoogleFonts.outfit(
                        color: AppColors.neonBlue,
                        fontSize: 13,
                        fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                GeminiKeyField(controller: _keyController, onSubmitted: (_) => _saveKey()),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    key: const ValueKey('save-key'),
                    onPressed: _saveKey,
                    child: Text('Save key',
                        style: GoogleFonts.outfit(
                            color: AppColors.neonBlue, fontWeight: FontWeight.w700)),
                  ),
                ),
                const SizedBox(height: 8),
                _Section(children: [
                  _ActionTile(
                    icon: Icons.privacy_tip_outlined,
                    label: 'Privacy policy',
                    trailing: const Icon(Icons.open_in_new_rounded,
                        size: 18, color: AppColors.textSecondary),
                    onTap: () => openPrivacyPolicy(context),
                  ),
                ]),
                const SizedBox(height: 16),
                _Section(children: [
                  _ActionTile(
                    icon: Icons.delete_forever_rounded,
                    label: 'Delete all my data',
                    color: AppColors.statusCancelled,
                    onTap: _confirmAndDelete,
                  ),
                ]),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                  child: Text(
                    'Everything Carta keeps (profile, plans, ratings, API key) is stored '
                    'only on this phone. Deleting it cannot be undone.',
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

/// Confirmation dialog for erasing all data. Pops `true` to confirm.
class DeleteAccountDialog extends StatelessWidget {
  const DeleteAccountDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final body = GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 13, height: 1.5);
    return AlertDialog(
      backgroundColor: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: AppColors.surfaceBorder),
      ),
      title: Text('Delete all your data?',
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
              '• Your profile and preferences\n'
              '• All saved plans, bookings and ratings\n'
              '• Your Gemini API key',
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
