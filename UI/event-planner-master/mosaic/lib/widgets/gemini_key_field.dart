import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../core/app_config.dart';
import '../theme/app_theme.dart';
import 'privacy_policy_link.dart';

/// Password-style field for the user's own Gemini API key, with a link to
/// get a free key.
class GeminiKeyField extends StatefulWidget {
  const GeminiKeyField({super.key, required this.controller, this.onSubmitted});

  final TextEditingController controller;
  final ValueChanged<String>? onSubmitted;

  @override
  State<GeminiKeyField> createState() => _GeminiKeyFieldState();
}

class _GeminiKeyFieldState extends State<GeminiKeyField> {
  bool _obscure = true;

  @override
  Widget build(BuildContext context) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: const BorderSide(color: AppColors.surfaceBorder),
    );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      TextField(
        key: const ValueKey('gemini-key'),
        controller: widget.controller,
        obscureText: _obscure,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.done,
        onSubmitted: widget.onSubmitted,
        style: const TextStyle(color: AppColors.textPrimary, fontSize: 15),
        cursorColor: AppColors.neonBlue,
        decoration: InputDecoration(
          filled: true,
          fillColor: AppColors.surface,
          hintText: 'Paste your Gemini API key',
          hintStyle: TextStyle(color: AppColors.textSecondary.withValues(alpha: 0.6)),
          border: border,
          enabledBorder: border,
          focusedBorder: border.copyWith(
              borderSide: const BorderSide(color: AppColors.neonBlue)),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          suffixIcon: IconButton(
            tooltip: _obscure ? 'Show key' : 'Hide key',
            icon: Icon(_obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded,
                color: AppColors.textSecondary),
            onPressed: () => setState(() => _obscure = !_obscure),
          ),
        ),
      ),
      const SizedBox(height: 6),
      Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text('Carta plans with Google Gemini using your own key. ',
            style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 12)),
        GestureDetector(
          onTap: () => openExternalUrl(context, AppConfig.geminiKeyUrl),
          child: Text('Get a free key',
              style: GoogleFonts.outfit(
                  color: AppColors.neonBlue,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  decoration: TextDecoration.underline,
                  decorationColor: AppColors.neonBlue)),
        ),
      ]),
    ]);
  }
}
