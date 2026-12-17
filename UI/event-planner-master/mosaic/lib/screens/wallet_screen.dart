import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';
import '../theme/app_theme.dart';
import '../core/powersync_connector.dart';
import '../core/supabase_connector.dart';
import '../services/supabase_write_service.dart';

/// A Wallet entry: a `booking_status` row plus the stop and plan it books.
class Booking {
  final String id;
  final String status; // pending | confirmed | cancelled
  final String? url;
  final String stopName;
  final String? stopTime;
  final String? planTitle;
  final String? planDate;

  const Booking({
    required this.id,
    required this.status,
    this.url,
    required this.stopName,
    this.stopTime,
    this.planTitle,
    this.planDate,
  });

  /// From a flat row: booking_status columns plus optional stop_name,
  /// stop_time, plan_title and plan_date (see the queries below).
  factory Booking.fromRow(Map<String, dynamic> r) {
    final status = r['status']?.toString() ?? 'pending';
    final stopName = r['stop_name']?.toString();
    final stopId = r['itinerary_stop_id']?.toString() ?? '';
    return Booking(
      id: r['id']?.toString() ?? '',
      status: bookingStatuses.contains(status) ? status : 'pending',
      url: r['external_booking_url']?.toString(),
      stopName: (stopName != null && stopName.isNotEmpty)
          ? stopName
          : 'Booking #${stopId.length >= 8 ? stopId.substring(0, 8) : stopId}',
      stopTime: r['stop_time']?.toString(),
      planTitle: r['plan_title']?.toString(),
      planDate: r['plan_date']?.toString(),
    );
  }
}

// ---------------------------------------------------------------------------
// Data sources
// ---------------------------------------------------------------------------

/// Where the Wallet reads bookings from and writes status changes to.
/// Injectable for tests.
abstract class BookingRepository {
  Stream<List<Booking>> watchBookings(String userId);

  Future<bool> updateStatus(String bookingId, String status) =>
      SupabaseWriteService.instance.updateBookingStatus(bookingId, status);
}

/// Local PowerSync database: live updates and available offline.
class PowerSyncBookingRepository extends BookingRepository {
  @override
  Stream<List<Booking>> watchBookings(String userId) {
    return powersyncDatabase.watch(
      'SELECT b.*, s.name AS stop_name, s.time AS stop_time, '
      'i.title AS plan_title, i.date AS plan_date '
      'FROM booking_status b '
      'LEFT JOIN itinerary_stops s ON s.id = b.itinerary_stop_id '
      'LEFT JOIN itineraries i ON i.id = s.itinerary_id '
      'WHERE b.user_id = ? '
      'ORDER BY i.date DESC, s.sequence_order ASC, b.created_at DESC',
      parameters: [userId],
    ).map((rs) => [for (final r in rs) Booking.fromRow(Map<String, dynamic>.from(r))]);
  }
}

/// Supabase REST: used until PowerSync has synced at least once (or when it
/// is not configured). Needs a connection.
class RestBookingRepository extends BookingRepository {
  @override
  Stream<List<Booking>> watchBookings(String userId) async* {
    final rows = await supabase
        .from('booking_status')
        .select('*, itinerary_stops(name, time, sequence_order, itineraries(title, date))')
        .eq('user_id', userId)
        .order('created_at', ascending: false);
    yield [
      for (final row in rows)
        Booking.fromRow({
          ...Map<String, dynamic>.from(row),
          ..._flattenStop(row['itinerary_stops']),
        }),
    ];
  }

  static Map<String, dynamic> _flattenStop(Object? stop) {
    if (stop is! Map) return const {};
    final itin = stop['itineraries'];
    return {
      'stop_name': stop['name'],
      'stop_time': stop['time'],
      if (itin is Map) 'plan_title': itin['title'],
      if (itin is Map) 'plan_date': itin['date'],
    };
  }
}

/// Opens a booking page in the browser; returns false if it couldn't.
typedef LinkOpener = Future<bool> Function(Uri uri);

Future<bool> _openExternally(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (e) {
    debugPrint('WalletScreen: could not open $uri: $e');
    return false;
  }
}

// ---------------------------------------------------------------------------
// Screen
// ---------------------------------------------------------------------------

/// Wallet — the status of the user's bookings (pending / confirmed /
/// cancelled) with a link to each booking page. A pending booking is created
/// for every stop with a booking link when a plan is saved.
class WalletScreen extends StatefulWidget {
  final BookingRepository? repository;
  final String? userId;
  final LinkOpener? openLink;
  const WalletScreen({super.key, this.repository, this.userId, this.openLink});

  @override
  State<WalletScreen> createState() => _WalletScreenState();
}

class _WalletScreenState extends State<WalletScreen> {
  late BookingRepository _repo;
  late Stream<List<Booking>> _bookings;
  StreamSubscription? _statusSub;

  String get _userId => widget.userId ?? currentUserId ?? '';

  @override
  void initState() {
    super.initState();
    _repo = widget.repository ?? _pickRepository();
    _bookings = _repo.watchBookings(_userId);
    SupabaseWriteService.changes.addListener(_onDataChanged);

    // Switch from REST to the local database once the first sync finishes.
    if (widget.repository == null && isPowerSyncReady && _repo is RestBookingRepository) {
      _statusSub = powersyncDatabase.statusStream.listen((s) {
        if (s.hasSynced == true && _repo is RestBookingRepository && mounted) {
          setState(() {
            _repo = PowerSyncBookingRepository();
            _bookings = _repo.watchBookings(_userId);
          });
        }
      });
    }
  }

  BookingRepository _pickRepository() =>
      hasPowerSyncData ? PowerSyncBookingRepository() : RestBookingRepository();

  @override
  void dispose() {
    SupabaseWriteService.changes.removeListener(_onDataChanged);
    _statusSub?.cancel();
    super.dispose();
  }

  void _onDataChanged() {
    if (mounted && _repo is RestBookingRepository) _reload();
  }

  Future<void> _reload() async {
    setState(() {
      if (widget.repository == null) _repo = _pickRepository();
      _bookings = _repo.watchBookings(_userId);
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

  Future<void> _setStatus(Booking b, String status) async {
    if (b.status == status) return;
    final ok = await _repo.updateStatus(b.id, status);
    if (!ok) {
      _snack("Couldn't update the booking. Check your connection.");
    } else if (widget.repository != null) {
      _reload(); // injected (test) repositories have no live updates
    }
  }

  Future<void> _open(Booking b) async {
    final uri = Uri.tryParse(b.url ?? '');
    final ok = isBookableUrl(b.url) && uri != null && await (widget.openLink ?? _openExternally)(uri);
    if (!ok) _snack("Couldn't open the booking page.");
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        title: Text('Wallet',
            style: GoogleFonts.outfit(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w700,
              fontSize: 18,
            )),
      ),
      body: StreamBuilder<List<Booking>>(
        stream: _bookings,
        builder: (context, snap) {
          if (snap.hasError) {
            debugPrint('WalletScreen load error: ${snap.error}');
            return _WalletError(onRetry: _reload);
          }
          if (!snap.hasData) {
            return const Center(child: CircularProgressIndicator(color: AppColors.neonBlue));
          }
          final rows = snap.data!;
          return RefreshIndicator(
            onRefresh: _reload,
            color: AppColors.neonBlue,
            child: rows.isEmpty
                ? ListView(children: const [SizedBox(height: 120), _EmptyWallet()])
                : BookingList(bookings: rows, onStatus: _setStatus, onOpen: _open),
          );
        },
      ),
    );
  }
}

/// The list of bookings with status controls.
class BookingList extends StatelessWidget {
  final List<Booking> bookings;
  final void Function(Booking booking, String status) onStatus;
  final void Function(Booking booking) onOpen;
  const BookingList({
    super.key,
    required this.bookings,
    required this.onStatus,
    required this.onOpen,
  });

  static Color colorFor(String status) => switch (status) {
        'confirmed' => AppColors.statusConfirmed,
        'cancelled' => AppColors.statusCancelled,
        _ => AppColors.statusPending,
      };

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: bookings.length,
      itemBuilder: (_, i) {
        final b = bookings[i];
        final statusColor = colorFor(b.status);
        final subtitle = [
          if (b.planTitle != null && b.planTitle!.isNotEmpty) b.planTitle!,
          if (b.planDate != null && b.planDate!.isNotEmpty) b.planDate!,
          if (b.stopTime != null && b.stopTime!.isNotEmpty) b.stopTime!,
        ].join(' · ');

        return Container(
          key: ValueKey('booking-${b.id}'),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.surfaceBorder),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: statusColor,
                  boxShadow: [
                    BoxShadow(color: statusColor.withValues(alpha: 0.5), blurRadius: 6),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(b.stopName,
                      style: GoogleFonts.outfit(
                        color: AppColors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      )),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(subtitle,
                        style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 11)),
                  ],
                  const SizedBox(height: 2),
                  Text(b.status.toUpperCase(),
                      style: GoogleFonts.outfit(
                        color: statusColor,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1,
                      )),
                ]),
              ),
              if (isBookableUrl(b.url))
                GestureDetector(
                  onTap: () => onOpen(b),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      gradient: AppGradients.primary,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text('Open',
                        style: GoogleFonts.outfit(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        )),
                  ),
                ),
            ]),
            const SizedBox(height: 10),
            Wrap(spacing: 8, children: [
              for (final (status, label) in const [
                ('pending', 'Pending'),
                ('confirmed', 'Booked'),
                ('cancelled', 'Cancelled'),
              ])
                ChoiceChip(
                  key: ValueKey('booking-${b.id}-$status'),
                  label: Text(label, style: GoogleFonts.outfit(fontSize: 11)),
                  selected: b.status == status,
                  selectedColor: colorFor(status).withValues(alpha: 0.25),
                  onSelected: (_) => onStatus(b, status),
                ),
            ]),
          ]),
        );
      },
    );
  }
}

class _WalletError extends StatelessWidget {
  final VoidCallback onRetry;
  const _WalletError({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.cloud_off_rounded, color: AppColors.deepBlue, size: 48),
        const SizedBox(height: 16),
        Text("Couldn't load your bookings",
            style: GoogleFonts.outfit(
              color: AppColors.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            )),
        const SizedBox(height: 12),
        TextButton(onPressed: onRetry, child: const Text('Retry')),
      ]),
    );
  }
}

class _EmptyWallet extends StatelessWidget {
  const _EmptyWallet();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.account_balance_wallet_rounded,
            color: AppColors.deepBlue, size: 48),
        const SizedBox(height: 16),
        Text('No bookings yet',
            style: GoogleFonts.outfit(
              color: AppColors.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            )),
        const SizedBox(height: 8),
        Text('Save a plan with ticketed stops and they appear here',
            textAlign: TextAlign.center,
            style: GoogleFonts.outfit(color: AppColors.textSecondary, fontSize: 13)),
      ]),
    );
  }
}
