import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';
import '../theme/app_theme.dart';
import '../services/local_store.dart';
import '../services/local_write_service.dart';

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
      LocalWriteService.instance.updateBookingStatus(bookingId, status);
}

/// Joins bookings with their stop and plan, newest plan first.
List<Booking> joinBookings(
  List<Map<String, dynamic>> bookings,
  List<Map<String, dynamic>> stops,
  List<Map<String, dynamic>> itineraries,
) {
  final stopById = {for (final s in stops) s['id']: s};
  final itinById = {for (final i in itineraries) i['id']: i};
  final rows = [
    for (final b in bookings)
      () {
        final stop = stopById[b['itinerary_stop_id']];
        final itin = stop == null ? null : itinById[stop['itinerary_id']];
        return {
          ...b,
          if (stop != null) 'stop_name': stop['name'],
          if (stop != null) 'stop_time': stop['time'],
          if (stop != null) 'sequence_order': stop['sequence_order'],
          if (itin != null) 'plan_title': itin['title'],
          if (itin != null) 'plan_date': itin['date'],
        };
      }(),
  ];
  int seq(Map r) => (r['sequence_order'] as num?)?.toInt() ?? 0;
  rows.sort((a, b) {
    final d = '${b['plan_date'] ?? ''}'.compareTo('${a['plan_date'] ?? ''}');
    if (d != 0) return d;
    final s = seq(a).compareTo(seq(b));
    if (s != 0) return s;
    return '${b['created_at'] ?? ''}'.compareTo('${a['created_at'] ?? ''}');
  });
  return [for (final r in rows) Booking.fromRow(r)];
}

/// Bookings saved on this phone. Emits again after every change.
class LocalBookingRepository extends BookingRepository {
  LocalBookingRepository({LocalStore? store}) : _store = store ?? LocalStore.instance;
  final LocalStore _store;

  @override
  Stream<List<Booking>> watchBookings(String userId) {
    late StreamController<List<Booking>> controller;
    void emit() => controller.add(joinBookings(
          [for (final b in _store.rows('booking_status')) if (b['user_id'] == userId) b],
          _store.rows('itinerary_stops'),
          _store.rows('itineraries'),
        ));
    controller = StreamController<List<Booking>>(
      onListen: () {
        emit();
        _store.changes.addListener(emit);
      },
      onCancel: () => _store.changes.removeListener(emit),
    );
    return controller.stream;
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
  String get _userId => widget.userId ?? localUserId;

  @override
  void initState() {
    super.initState();
    _repo = widget.repository ?? LocalBookingRepository();
    _bookings = _repo.watchBookings(_userId);
  }

  Future<void> _reload() async {
    setState(() {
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
