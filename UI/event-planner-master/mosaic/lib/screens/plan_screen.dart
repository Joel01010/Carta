import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_theme.dart';
import '../core/powersync_connector.dart';
import '../core/supabase_connector.dart';
import '../services/carta_api_service.dart';
import '../services/supabase_write_service.dart';
import '../widgets/itinerary_card.dart';
import '../widgets/timeline_route_widget.dart';

/// A saved plan: its `itineraries` row and its `itinerary_stops` rows
/// (ordered by sequence_order).
class SavedPlan {
  final Map<String, dynamic> itinerary;
  final List<Map<String, dynamic>> stops;
  const SavedPlan(this.itinerary, this.stops);

  String get id => itinerary['id']?.toString() ?? '';
  String get date => itinerary['date']?.toString() ?? '';
  String get title => itinerary['title']?.toString() ?? '';
}

String _isoDay(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

int _asInt(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

/// Groups stop rows under their itinerary rows. Stops are ordered by
/// sequence_order; stops whose itinerary is not in [itineraries] are dropped.
List<SavedPlan> groupPlans(
  List<Map<String, dynamic>> itineraries,
  List<Map<String, dynamic>> stops,
) {
  final byItin = <String, List<Map<String, dynamic>>>{};
  for (final s in stops) {
    byItin.putIfAbsent(s['itinerary_id']?.toString() ?? '', () => []).add(s);
  }
  return [
    for (final itin in itineraries)
      SavedPlan(
        itin,
        (byItin[itin['id']?.toString() ?? ''] ?? [])
          ..sort((a, b) => _asInt(a['sequence_order']).compareTo(_asInt(b['sequence_order']))),
      ),
  ];
}

/// Upcoming plans (today or later) first, soonest first; then past plans,
/// most recent first. Ties keep the newest-created plan on top.
List<SavedPlan> sortPlans(List<SavedPlan> plans, {DateTime? now}) {
  final today = _isoDay(now ?? DateTime.now());
  int byCreatedDesc(SavedPlan a, SavedPlan b) => (b.itinerary['created_at']?.toString() ?? '')
      .compareTo(a.itinerary['created_at']?.toString() ?? '');
  final upcoming = plans.where((p) => p.date.compareTo(today) >= 0).toList()
    ..sort((a, b) {
      final c = a.date.compareTo(b.date);
      return c != 0 ? c : byCreatedDesc(a, b);
    });
  final past = plans.where((p) => p.date.compareTo(today) < 0).toList()
    ..sort((a, b) {
      final c = b.date.compareTo(a.date);
      return c != 0 ? c : byCreatedDesc(a, b);
    });
  return [...upcoming, ...past];
}

/// Maps an `itinerary_stops` row to the timeline's item model.
ItineraryItem stopRowToItem(Map<String, dynamic> r) {
  final stopType = r['stop_type']?.toString() ?? 'event';
  final emoji = switch (stopType) {
    'meal' => '🍽️',
    'event' => '🎭',
    'drinks' => '🍹',
    'fuel' => '⛽',
    _ => '📍',
  };
  return ItineraryItem(
    id: r['id']?.toString(),
    emoji: emoji,
    title: r['name']?.toString() ?? '',
    time: r['time']?.toString() ?? '',
    location: r['address']?.toString() ?? '',
    isSynced: true,
    category: stopType,
  );
}

// ---------------------------------------------------------------------------
// Data sources
// ---------------------------------------------------------------------------

/// Where My Plan reads saved plans from. Injectable for tests.
abstract class PlanRepository {
  Stream<List<SavedPlan>> watchPlans(String userId);

  Future<bool> deletePlan(SavedPlan plan) => SupabaseWriteService.instance.deletePlan(
        plan.id,
        stopIds: [for (final s in plan.stops) s['id']?.toString() ?? ''],
      );

  /// POST /api/rate — feeds the preferences used for future plans.
  Future<bool> rateStop(String stopId, String rating) =>
      CartaApiService.instance.rateStop(stopId: stopId, rating: rating);
}

/// Local PowerSync database: live updates and available offline.
class PowerSyncPlanRepository extends PlanRepository {
  @override
  Stream<List<SavedPlan>> watchPlans(String userId) {
    return powersyncDatabase
        .watch(
          'SELECT * FROM itineraries WHERE user_id = ?',
          parameters: [userId],
          triggerOnTables: const ['itineraries', 'itinerary_stops'],
        )
        .asyncMap((itins) async {
      final stops = await powersyncDatabase.getAll(
        'SELECT s.* FROM itinerary_stops s '
        'JOIN itineraries i ON i.id = s.itinerary_id WHERE i.user_id = ?',
        [userId],
      );
      return groupPlans(
        [for (final r in itins) Map<String, dynamic>.from(r)],
        [for (final r in stops) Map<String, dynamic>.from(r)],
      );
    });
  }
}

/// Supabase REST: used until PowerSync has synced at least once (or when it
/// is not configured). Needs a connection.
class RestPlanRepository extends PlanRepository {
  @override
  Stream<List<SavedPlan>> watchPlans(String userId) async* {
    final rows = await supabase
        .from('itineraries')
        .select('*, itinerary_stops(*)')
        .eq('user_id', userId)
        .eq('saved', true);
    final itins = <Map<String, dynamic>>[];
    final stops = <Map<String, dynamic>>[];
    for (final row in rows) {
      final itin = Map<String, dynamic>.from(row);
      final children = itin.remove('itinerary_stops');
      itins.add(itin);
      if (children is List) {
        stops.addAll(children.map((s) => Map<String, dynamic>.from(s as Map)));
      }
    }
    yield groupPlans(itins, stops);
  }
}

// ---------------------------------------------------------------------------
// Screen
// ---------------------------------------------------------------------------

/// My Plan — every plan the user saved, laid out as a timeline of stops.
class PlanScreen extends StatefulWidget {
  /// Overrides for tests; by default the signed-in user and the best
  /// available data source are used.
  final PlanRepository? repository;
  final String? userId;
  const PlanScreen({super.key, this.repository, this.userId});

  @override
  State<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends State<PlanScreen> {
  late PlanRepository _repo;
  late Stream<List<SavedPlan>> _plans;
  StreamSubscription? _statusSub;

  String get _userId => widget.userId ?? currentUserId ?? '';

  @override
  void initState() {
    super.initState();
    _repo = widget.repository ?? _pickRepository();
    _plans = _repo.watchPlans(_userId);
    SupabaseWriteService.changes.addListener(_onDataChanged);

    // Switch from REST to the local database once the first sync finishes.
    if (widget.repository == null && isPowerSyncReady && _repo is RestPlanRepository) {
      _statusSub = powersyncDatabase.statusStream.listen((s) {
        if (s.hasSynced == true && _repo is RestPlanRepository && mounted) {
          setState(() {
            _repo = PowerSyncPlanRepository();
            _plans = _repo.watchPlans(_userId);
          });
        }
      });
    }
  }

  PlanRepository _pickRepository() =>
      hasPowerSyncData ? PowerSyncPlanRepository() : RestPlanRepository();

  @override
  void dispose() {
    SupabaseWriteService.changes.removeListener(_onDataChanged);
    _statusSub?.cancel();
    super.dispose();
  }

  /// A plan was saved/deleted elsewhere: REST reads have no live updates.
  void _onDataChanged() {
    if (mounted && _repo is RestPlanRepository) _reload();
  }

  Future<void> _reload() async {
    setState(() {
      if (widget.repository == null) _repo = _pickRepository();
      _plans = _repo.watchPlans(_userId);
    });
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: AppColors.surface,
      behavior: SnackBarBehavior.floating,
    ));
  }

  Future<void> _rate(Map<String, dynamic> stop, bool liked) async {
    final stopId = stop['id']?.toString() ?? '';
    if (stopId.isEmpty) return;
    final name = stop['name']?.toString() ?? 'this stop';
    final ok = await _repo.rateStop(stopId, liked ? 'liked' : 'skipped');
    if (!ok) {
      _snack("Couldn't save your rating. Check your connection.");
    } else if (liked) {
      _snack('Liked $name — Carta will suggest more like this');
    } else {
      _snack('Skipped $name');
    }
  }

  Future<void> _delete(SavedPlan plan) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Delete this plan?'),
        content: Text('"${plan.title}" and its bookings will be removed.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true) return;
    final ok = await _repo.deletePlan(plan);
    if (!ok) _snack("Couldn't delete the plan. Try again.");
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        title: Text('My Plan',
            style: GoogleFonts.outfit(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w700,
              fontSize: 18,
            )),
      ),
      body: StreamBuilder<List<SavedPlan>>(
        stream: _plans,
        builder: (context, snap) {
          if (snap.hasError) {
            debugPrint('PlanScreen load error: ${snap.error}');
            return _PlanError(onRetry: _reload);
          }
          if (!snap.hasData) {
            return const Center(child: CircularProgressIndicator(color: AppColors.neonBlue));
          }
          final plans = sortPlans(snap.data!);
          return RefreshIndicator(
            onRefresh: _reload,
            color: AppColors.neonBlue,
            child: plans.isEmpty
                ? ListView(children: const [SizedBox(height: 120), _EmptyPlan()])
                : PlanListView(plans: plans, onRate: _rate, onDelete: _delete),
          );
        },
      ),
    );
  }
}

/// The list of saved plans, each expandable to its timeline of stops.
class PlanListView extends StatelessWidget {
  final List<SavedPlan> plans;
  final void Function(Map<String, dynamic> stop, bool liked)? onRate;
  final void Function(SavedPlan plan)? onDelete;
  final DateTime? now;
  const PlanListView({super.key, required this.plans, this.onRate, this.onDelete, this.now});

  String _dateLabel(String date) {
    final today = now ?? DateTime.now();
    if (date == _isoDay(today)) return 'Today';
    if (date == _isoDay(today.add(const Duration(days: 1)))) return 'Tomorrow';
    if (date.compareTo(_isoDay(today)) < 0) return '$date · past';
    return date;
  }

  @override
  Widget build(BuildContext context) {
    final today = _isoDay(now ?? DateTime.now());
    return ListView.builder(
      padding: const EdgeInsets.only(top: 8, bottom: 40),
      itemCount: plans.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
            child: Text('Swipe a stop right to like it, left to skip it.',
                style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 12)),
          );
        }
        final plan = plans[i - 1];
        final items = plan.stops.map(stopRowToItem).toList();
        return Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            key: ValueKey('plan-${plan.id}'),
            initiallyExpanded: i == 1,
            tilePadding: const EdgeInsets.symmetric(horizontal: 20),
            title: Text(plan.title,
                style: GoogleFonts.outfit(
                  color: AppColors.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                )),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    gradient: AppGradients.primary,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text('₹${plan.itinerary['total_cost_estimate'] ?? 0}',
                      style: GoogleFonts.outfit(
                          color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                      '${_dateLabel(plan.date)} · ${plan.stops.length} '
                      '${plan.stops.length == 1 ? 'stop' : 'stops'}',
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 12)),
                ),
              ]),
            ),
            children: [
              if (items.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text('No stops in this plan',
                      style: GoogleFonts.outfit(color: AppColors.textSecondary)),
                )
              else
                TimelineRouteWidget(
                  items: items,
                  heading: plan.date == today ? "Tonight's Route" : 'Route',
                  onRate: onRate == null
                      ? null
                      : (index, liked) => onRate!(plan.stops[index], liked),
                ),
              if (onDelete != null)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () => onDelete!(plan),
                    icon: const Icon(Icons.delete_outline_rounded,
                        size: 16, color: AppColors.textSecondary),
                    label: Text('Delete plan',
                        style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 12)),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _PlanError extends StatelessWidget {
  final VoidCallback onRetry;
  const _PlanError({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.cloud_off_rounded, color: AppColors.deepBlue, size: 48),
          const SizedBox(height: 16),
          Text("Couldn't load your plans",
              style: GoogleFonts.outfit(
                color: AppColors.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w600,
              )),
          const SizedBox(height: 8),
          Text('Check your connection and try again.',
              style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 13)),
          const SizedBox(height: 12),
          TextButton(onPressed: onRetry, child: const Text('Retry')),
        ]),
      ),
    );
  }
}

class _EmptyPlan extends StatelessWidget {
  const _EmptyPlan();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.calendar_today_rounded, color: AppColors.deepBlue, size: 48),
          const SizedBox(height: 16),
          Text('No plans yet',
              style: GoogleFonts.outfit(
                color: AppColors.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w600,
              )),
          const SizedBox(height: 8),
          Text('Ask Carta to plan your evening, then tap Save Plan',
              textAlign: TextAlign.center,
              style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 13)),
        ]),
      ),
    );
  }
}
