import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// Glassmorphic chat input bar with neon-blue glow. No pink/purple.
class GlassInputBar extends StatefulWidget {
  final ValueChanged<String>? onSubmitted;
  const GlassInputBar({super.key, this.onSubmitted});

  @override
  State<GlassInputBar> createState() => _GlassInputBarState();
}

class _GlassInputBarState extends State<GlassInputBar> {
  final _controller = TextEditingController();
  bool _hasFocus = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Max characters per message (the backend truncates at 2000).
  static const maxLength = 1000;

  bool get _enabled => widget.onSubmitted != null;

  void _submit() {
    final text = _controller.text.trim();
    // While Carta is busy the bar is disabled: keep the typed text instead of
    // silently clearing it.
    if (text.isEmpty || !_enabled) return;
    widget.onSubmitted!(text);
    _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      padding: const EdgeInsets.only(left: 16, right: 4, top: 2, bottom: 2),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(30),
        border: Border.all(
          color: _hasFocus
              ? AppColors.neonBlue.withValues(alpha: 0.7)
              : AppColors.surfaceBorder,
          width: 1.5,
        ),
        boxShadow: _hasFocus
            ? [
                BoxShadow(
                    color: AppColors.neonBlue.withValues(alpha: 0.25),
                    blurRadius: 20,
                    spreadRadius: 1),
              ]
            : [],
      ),
      child: Row(children: [
        const ExcludeSemantics(
          child: Icon(Icons.auto_awesome_rounded,
              color: AppColors.neonBlue, size: 20),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Focus(
            onFocusChange: (f) => setState(() => _hasFocus = f),
            child: TextField(
              controller: _controller,
              minLines: 1,
              maxLines: 4,
              maxLength: maxLength,
              textInputAction: TextInputAction.send,
              textCapitalization: TextCapitalization.sentences,
              style: const TextStyle(
                  color: AppColors.textPrimary, fontSize: 14),
              cursorColor: AppColors.neonBlue,
              cursorWidth: 2,
              decoration: const InputDecoration(
                hintText: 'Ask Carta anything… or type a plan',
                hintStyle: TextStyle(color: AppColors.textSecondary, fontSize: 14),
                hintMaxLines: 1,
                counterText: '',
                border: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 12),
              ),
              onSubmitted: (_) => _submit(),
            ),
          ),
        ),
        const SizedBox(width: 4),
        Semantics(
          button: true,
          enabled: _enabled,
          label: 'Send message',
          excludeSemantics: true,
          child: Tooltip(
            message: 'Send',
            child: InkResponse(
              onTap: _enabled ? _submit : null,
              radius: 24,
              child: SizedBox(
                width: 48,
                height: 48,
                child: Center(
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 200),
                    opacity: _enabled ? 1 : 0.4,
                    child: Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: AppGradients.primary,
                        boxShadow: [
                          BoxShadow(
                              color: AppColors.neonBlue.withValues(alpha: 0.4),
                              blurRadius: 12),
                        ],
                      ),
                      child: const Icon(Icons.send_rounded,
                          color: Colors.white, size: 17),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}
