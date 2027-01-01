import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/app_config.dart';
import '../services/local_store.dart';
import '../theme/app_theme.dart';

/// Reasons a user can give when reporting an AI reply or itinerary.
enum ReportReason {
  offensive('offensive', 'Offensive or harmful'),
  inaccurate('inaccurate', 'Inaccurate or made up'),
  unsafe('unsafe', 'Unsafe place or activity'),
  other('other', 'Other');

  const ReportReason(this.code, this.label);

  /// Value stored with the report.
  final String code;

  /// Text shown to the user.
  final String label;
}

/// Sends a report. Throws when it couldn't be recorded.
typedef ReportSender = Future<void> Function({
  required String reason,
  String? messageText,
  String? itineraryTitle,
});

/// Default [ReportSender]: keeps the report on the phone and, when a report
/// address was set at build time, opens an email to the developer with the
/// flagged text so they can review it.
Future<void> sendReport({
  required String reason,
  String? messageText,
  String? itineraryTitle,
}) async {
  await LocalStore.instance.insert('ai_reports', [
    {
      'id': newUuid(),
      'user_id': localUserId,
      'reason': reason,
      'message_text': messageText,
      'itinerary_title': itineraryTitle,
    }
  ]);
  if (AppConfig.reportEmail.isEmpty) return;
  final body = [
    'Reason: $reason',
    if (itineraryTitle != null && itineraryTitle.isNotEmpty) 'Plan: $itineraryTitle',
    if (messageText != null && messageText.isNotEmpty) 'Reply:\n$messageText',
  ].join('\n\n');
  final uri = Uri(
    scheme: 'mailto',
    path: AppConfig.reportEmail,
    query: 'subject=${Uri.encodeComponent('Carta AI report')}&body=${Uri.encodeComponent(body)}',
  );
  try {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (e) {
    debugPrint('ReportDialog: could not open email app: $e');
  }
}

/// Dialog that lets the user flag an AI response (Play AI-content policy).
///
/// Use [ReportDialog.show]; it shows a thank-you snackbar on success.
class ReportDialog extends StatefulWidget {
  const ReportDialog({
    super.key,
    this.messageText,
    this.itineraryTitle,
    this.sender,
  });

  /// The AI reply being reported, if any.
  final String? messageText;

  /// Title of the itinerary being reported, if any.
  final String? itineraryTitle;

  /// Injectable for tests; defaults to [sendReport].
  final ReportSender? sender;

  static const maxDetailsLength = 500;

  /// Shows the dialog. Returns true if a report was submitted.
  static Future<bool> show(
    BuildContext context, {
    String? messageText,
    String? itineraryTitle,
    ReportSender? sender,
  }) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final submitted = await showDialog<bool>(
      context: context,
      builder: (_) => ReportDialog(
        messageText: messageText,
        itineraryTitle: itineraryTitle,
        sender: sender,
      ),
    );
    if (submitted == true) {
      messenger?.showSnackBar(const SnackBar(
        content: Text('Thanks for letting us know. We\'ll review this response.'),
        backgroundColor: AppColors.surface,
        behavior: SnackBarBehavior.floating,
      ));
    }
    return submitted == true;
  }

  @override
  State<ReportDialog> createState() => _ReportDialogState();
}

class _ReportDialogState extends State<ReportDialog> {
  final _detailsController = TextEditingController();
  ReportReason? _reason;
  bool _submitting = false;
  String? _error;

  ReportSender get _send => widget.sender ?? sendReport;

  @override
  void dispose() {
    _detailsController.dispose();
    super.dispose();
  }

  String _reasonPayload(ReportReason reason) {
    final details = _detailsController.text.trim();
    if (reason != ReportReason.other || details.isEmpty) return reason.code;
    return '${reason.code}: $details';
  }

  Future<void> _submit() async {
    final reason = _reason;
    if (reason == null) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await _send(
        reason: _reasonPayload(reason),
        messageText: widget.messageText,
        itineraryTitle: widget.itineraryTitle,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = 'Couldn\'t send your report. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: AppColors.surfaceBorder),
      ),
      title: Text('Report response',
          style: GoogleFonts.outfit(
              color: AppColors.textPrimary, fontSize: 18, fontWeight: FontWeight.w700)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('What\'s wrong with this response?',
                style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 13)),
            const SizedBox(height: 8),
            RadioGroup<ReportReason>(
              groupValue: _reason,
              onChanged: (value) {
                if (!_submitting) setState(() => _reason = value);
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final reason in ReportReason.values)
                    RadioListTile<ReportReason>(
                      value: reason,
                      enabled: !_submitting,
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      activeColor: AppColors.neonBlue,
                      title: Text(reason.label,
                          style: GoogleFonts.outfit(
                              color: AppColors.textPrimary, fontSize: 14)),
                    ),
                ],
              ),
            ),
            if (_reason == ReportReason.other) ...[
              const SizedBox(height: 4),
              TextField(
                controller: _detailsController,
                enabled: !_submitting,
                maxLines: 3,
                minLines: 1,
                maxLength: ReportDialog.maxDetailsLength,
                style: GoogleFonts.outfit(color: AppColors.textPrimary, fontSize: 14),
                cursorColor: AppColors.neonBlue,
                decoration: InputDecoration(
                  hintText: 'Tell us more (optional)',
                  hintStyle: GoogleFonts.outfit(
                      color: AppColors.textSecondary.withValues(alpha: 0.6)),
                  filled: true,
                  fillColor: AppColors.background,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AppColors.surfaceBorder),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AppColors.surfaceBorder),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AppColors.neonBlue),
                  ),
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!,
                  style: GoogleFonts.outfit(color: AppColors.statusCancelled, fontSize: 12)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(false),
          child: Text('Cancel',
              style: GoogleFonts.outfit(color: AppColors.textSecondary)),
        ),
        TextButton(
          onPressed: (_reason == null || _submitting) ? null : _submit,
          child: _submitting
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.neonBlue),
                )
              : Text('Submit',
                  style: GoogleFonts.outfit(
                    color: _reason == null
                        ? AppColors.textSecondary.withValues(alpha: 0.5)
                        : AppColors.neonBlue,
                    fontWeight: FontWeight.w700,
                  )),
        ),
      ],
    );
  }
}
