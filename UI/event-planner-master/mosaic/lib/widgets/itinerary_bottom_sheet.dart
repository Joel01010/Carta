import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_theme.dart';
import '../models/chat_response.dart';
import 'report_dialog.dart';

/// Slide-up itinerary sheet shown when AI returns a plan.
class ItineraryBottomSheet extends StatelessWidget {
  final ItineraryModel itinerary;
  final VoidCallback onSave;
  final VoidCallback onRegenerate;

  /// Opens the route map; the button is hidden when null.
  final VoidCallback? onViewMap;

  const ItineraryBottomSheet({
    super.key,
    required this.itinerary,
    required this.onSave,
    required this.onRegenerate,
    this.onViewMap,
  });

  static Future<void> show(
    BuildContext context, {
    required ItineraryModel itinerary,
    required VoidCallback onSave,
    required VoidCallback onRegenerate,
    VoidCallback? onViewMap,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ItineraryBottomSheet(
        itinerary: itinerary,
        onSave: onSave,
        onRegenerate: onRegenerate,
        onViewMap: onViewMap,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.6,
      maxChildSize: 0.85,
      minChildSize: 0.35,
      builder: (_, controller) => Container(
        decoration: const BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(
            top: BorderSide(color: AppColors.surfaceBorder, width: 1),
            left: BorderSide(color: AppColors.surfaceBorder, width: 1),
            right: BorderSide(color: AppColors.surfaceBorder, width: 1),
          ),
        ),
        child: Column(children: [
          Expanded(
            child: ListView(controller: controller, padding: const EdgeInsets.fromLTRB(20, 20, 20, 8), children: [
          // Handle bar
          Center(
            child: Container(
              width: 40, height: 4,
              margin: const EdgeInsets.only(bottom: 16),
              decoration: BoxDecoration(
                color: AppColors.surfaceBorder,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),

          // Title
          Text(itinerary.title.isEmpty ? 'Your plan' : itinerary.title,
              style: GoogleFonts.outfit(
                color: AppColors.textPrimary,
                fontSize: 20,
                fontWeight: FontWeight.w700,
              )),
          const SizedBox(height: 4),
          Text(itinerary.summary,
              style: GoogleFonts.outfit(
                color: AppColors.textSecondary,
                fontSize: 13,
                height: 1.5,
              )),
          const SizedBox(height: 10),

          // Cost badge
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                gradient: AppGradients.primary,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text('₹${itinerary.totalCostEstimate}',
                  style: GoogleFonts.outfit(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  )),
            ),
            Text(itinerary.date,
                style: GoogleFonts.outfit(
                  color: AppColors.textSecondary, fontSize: 12)),
          ]),
          const SizedBox(height: 18),

          // Horizontal stop cards — height grows with the user's font size.
          SizedBox(
            height: 70 + MediaQuery.textScalerOf(context).scale(64),
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: itinerary.stops.length,
              itemBuilder: (_, i) => _StopCard(stop: itinerary.stops[i]),
            ),
          ),
          if (itinerary.stops.isEmpty)
            Text('No stops in this plan.',
                style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 13)),
          const SizedBox(height: 12),
          Text(
            'Want changes? Ask for them in the chat, or tap Regenerate for a different plan.',
            style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 12, height: 1.4),
          ),
          if (onViewMap != null) ...[
            const SizedBox(height: 8),
            Center(
              child: TextButton.icon(
                onPressed: onViewMap,
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                icon: const Icon(Icons.map_rounded, size: 18, color: AppColors.neonBlue),
                label: Text('View on map',
                    style: GoogleFonts.outfit(color: AppColors.neonBlue, fontSize: 13)),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Center(
            child: TextButton.icon(
              onPressed: () => ReportDialog.show(
                context,
                itineraryTitle: itinerary.title,
                messageText: itinerary.summary,
              ),
              icon: const Icon(Icons.outlined_flag_rounded,
                  size: 16, color: AppColors.textSecondary),
              label: Text('Report this plan',
                  style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 12)),
            ),
          ),
        ]),
          ),
          // Buttons stay pinned so they're reachable without dragging the sheet.
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: Row(children: [
                Expanded(
                  child: _ActionButton(
                    label: 'Save Plan',
                    icon: Icons.bookmark_rounded,
                    gradient: AppGradients.primaryReversed,
                    onTap: () {
                      onSave();
                      Navigator.pop(context);
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _ActionButton(
                    label: 'Regenerate',
                    icon: Icons.refresh_rounded,
                    gradient: null,
                    onTap: () {
                      Navigator.pop(context);
                      onRegenerate();
                    },
                  ),
                ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

class _StopCard extends StatelessWidget {
  final StopModel stop;
  const _StopCard({required this.stop});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 160,
      margin: const EdgeInsets.only(right: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.surfaceBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(stop.emoji, style: const TextStyle(fontSize: 24), textScaler: TextScaler.noScaling),
        const SizedBox(height: 6),
        Text(stop.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.outfit(
              color: AppColors.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            )),
        const Spacer(),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Flexible(
            child: Text(stop.time,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.outfit(
                  color: AppColors.neonBlue, fontSize: 11, fontWeight: FontWeight.w500)),
          ),
          const SizedBox(width: 4),
          Text('₹${stop.costEstimate}',
              style: GoogleFonts.outfit(
                color: AppColors.textSecondary, fontSize: 11)),
        ]),
      ]),
    );
  }
}

class _ActionButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final LinearGradient? gradient;
  final VoidCallback onTap;

  const _ActionButton({
    required this.label,
    required this.icon,
    required this.gradient,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          gradient: gradient,
          color: gradient == null ? AppColors.surfaceBorder : null,
          borderRadius: BorderRadius.circular(24),
          boxShadow: gradient != null
              ? [BoxShadow(color: AppColors.neonBlue.withValues(alpha: 0.3), blurRadius: 12)]
              : [],
        ),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, color: Colors.white, size: 18),
          const SizedBox(width: 6),
          Flexible(
            child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.outfit(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                )),
          ),
        ]),
      ),
      ),
    );
  }
}
