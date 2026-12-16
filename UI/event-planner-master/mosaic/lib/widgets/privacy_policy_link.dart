import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/app_config.dart';
import '../theme/app_theme.dart';

/// Opens [url] in the external browser, showing a snackbar if that fails.
Future<void> openExternalUrl(BuildContext context, String url) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final uri = Uri.tryParse(url);
  var opened = false;
  if (url.isNotEmpty && uri != null && uri.hasScheme) {
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('openExternalUrl failed for $url: $e');
    }
  }
  if (!opened) {
    messenger?.showSnackBar(const SnackBar(
      content: Text("Couldn't open the link. Please try again later."),
      backgroundColor: AppColors.surface,
      behavior: SnackBarBehavior.floating,
    ));
  }
}

/// Opens the privacy policy configured via PRIVACY_POLICY_URL.
Future<void> openPrivacyPolicy(BuildContext context) =>
    openExternalUrl(context, AppConfig.privacyPolicyUrl);

/// Small "Privacy policy" text link.
class PrivacyPolicyLink extends StatelessWidget {
  const PrivacyPolicyLink({super.key});

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: () => openPrivacyPolicy(context),
      style: TextButton.styleFrom(
        foregroundColor: AppColors.textSecondary,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        minimumSize: const Size(48, 36),
      ),
      child: Text('Privacy policy',
          style: GoogleFonts.outfit(
            fontSize: 12,
            decoration: TextDecoration.underline,
            decorationColor: AppColors.textSecondary,
          )),
    );
  }
}
