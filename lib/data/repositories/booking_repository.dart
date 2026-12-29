import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:uuid/uuid.dart';
import '../../core/constants/app_constants.dart';
import '../models/booking_draft.dart';
import '../models/booking_model.dart';
import '../models/seat_model.dart';
import '../models/show_model.dart';
import '../models/ticket_model.dart';
import '../services/local_storage_service.dart';
import 'booking_repository_interface.dart';
import 'metro_repository.dart';
import 'offer_repository.dart';

class BookingRepository implements BookingRepositoryInterface {
  static const _uuid = Uuid();
  final LocalStorageService _storage;
  static final _pending = <String>{};
  final String? owner;

  BookingRepository({required this.owner, LocalStorageService? storage})
    : _storage = storage ?? LocalStorageService();

  String get _user {
    final id = owner;
    if (id == null || id.isEmpty) throw StateError('Sign in to access tickets');
    return id;
  }

  BookingModel _withStatus(BookingModel booking) {
    if (booking.status != TicketStatus.upcoming) return booking;
    final now = DateTime.now();
    if (booking.type == BookingType.metro) {
      final expiry = booking.createdAt.add(
        const Duration(minutes: AppConstants.metroTicketValidMinutes),
      );
      if (!now.isBefore(expiry)) {
        return booking.copyWith(status: TicketStatus.expired);
      }
    } else if (booking.date.isBefore(DateTime(now.year, now.month, now.day))) {
      return booking.copyWith(status: TicketStatus.completed);
    }
    return booking;
  }

  @override
  Future<List<BookingModel>> getAll() async {
    final id = _user;
    if (AppConstants.demoMode) {
      return _storage.savedBookings(owner: id).map(_withStatus).toList();
    }
    if (FirebaseAuth.instance.currentUser?.uid != id) {
      throw StateError('Session expired');
    }
    final result = await FirebaseFirestore.instance
        .collection('users')
        .doc(id)
        .collection('bookings')
        .orderBy('createdAt', descending: true)
        .get();
    return result.docs
        .where((doc) => TicketStatus.values.any((s) => s.name == doc['status']))
        .map((doc) {
          final data = doc.data();
          return _withStatus(
            BookingModel.fromMap({
              ...data,
              'id': doc.id,
              'createdAt': (data['createdAt'] as Timestamp)
                  .toDate()
                  .toIso8601String(),
              'totalAmount': data['finalAmount'] ?? data['totalAmount'],
            }),
          );
        })
        .toList();
  }

  @override
  Future<List<BookingModel>> getByStatus(TicketStatus status) async =>
      (await getAll()).where((b) => b.status == status).toList();

  @override
  Future<BookingModel?> getById(String id) async {
    for (final booking in await getAll()) {
      if (booking.id == id) return booking;
    }
    return null;
  }

  @override
  Future<void> cancelBooking(String id) async {
    if (!AppConstants.demoMode) {
      throw StateError('Cancellation requires a backend');
    }
    final booking = await getById(id);
    if (booking == null || booking.status != TicketStatus.upcoming) {
      throw StateError('Ticket is unavailable for cancellation');
    }
    await _storage.saveBooking(
      _user,
      booking.copyWith(status: TicketStatus.cancelled),
    );
  }

  // Inventory is shared on this device. Only aggregate availability reaches the UI.
  Iterable<BookingModel> get _active =>
      _storage.savedBookings().where((b) => b.status != TicketStatus.cancelled);

  Set<String> reservedSeats(String showId) => AppConstants.demoMode
      ? _active.where((b) => b.showId == showId).expand((b) => b.seats).toSet()
      : {};

  int eventRemaining(String eventId, String category, int capacity) {
    if (!AppConstants.demoMode) return capacity;
    final sold = _active
        .where((b) => b.referenceId == eventId && b.category == category)
        .fold(0, (total, b) => total + b.quantity);
    return (capacity - sold).clamp(0, capacity);
  }

  void _validate(BookingDraft draft) {
    if (draft.quantity < 1 ||
        draft.quantity > AppConstants.maxSeatsPerBooking ||
        !draft.subtotal.isFinite ||
        draft.subtotal < 0) {
      throw StateError('Invalid ticket quantity or price');
    }
    switch (draft.type) {
      case BookingType.movie:
        if (draft.expiresAt == null ||
            !DateTime.now().isBefore(draft.expiresAt!)) {
          throw StateError('Seat selection expired. Select seats again.');
        }
        if (draft.showId == null ||
            draft.seats.toSet().length != draft.quantity ||
            draft.seats.length != draft.quantity ||
            draft.seats.any(reservedSeats(draft.showId!).contains)) {
          throw StateError('Seats unavailable. Select different seats.');
        }
      case BookingType.event:
        if (draft.category == null ||
            draft.capacity == null ||
            draft.quantity >
                eventRemaining(
                  draft.referenceId,
                  draft.category!,
                  draft.capacity!,
                )) {
          throw StateError('Insufficient tickets in this category');
        }
      case BookingType.metro:
        final from = draft.fromStation;
        final to = draft.toStation;
        if (from == null ||
            to == null ||
            from == to ||
            draft.quantity > AppConstants.maxMetroPassengers ||
            MetroRepository().findRoute(from, to).fare * draft.quantity !=
                draft.subtotal) {
          throw StateError('Check the route, passenger count and fare');
        }
    }
  }

  Future<BookingModel> payDemo(
    BookingDraft draft, {
    String? coupon,
    required double expectedTotal,
  }) async {
    if (!AppConstants.demoMode) {
      throw StateError('Production checkout is unavailable');
    }
    final user = _user;
    final id = draft.id;
    if (!_pending.add(id)) throw StateError('Checkout already in progress');
    try {
      double discount = 0;
      if (coupon != null) {
        final offers = OfferRepository();
        final offer = await offers.validateCode(coupon);
        final saving = offer == null
            ? null
            : offers.discountFor(
                offer,
                draft,
                _storage.savedBookings(owner: user),
              );
        if (saving == null) {
          throw StateError('Coupon expired or ineligible. Reapply a coupon.');
        }
        discount = saving;
      }
      final price = BookingPrice(
        draft.type,
        draft.quantity,
        draft.subtotal,
        discount: discount,
      );
      if (price.total != expectedTotal) {
        throw StateError('Price changed. Review checkout again.');
      }
      if (_storage.savedBookings(owner: user).any((b) => b.id == id)) {
        throw StateError('This checkout was already completed');
      }
      _validate(draft);
      final booking = BookingModel(
        id: id,
        bookingId: generateBookingId(),
        type: draft.type,
        referenceId: draft.referenceId,
        title: draft.title,
        imageUrl: draft.imageUrl,
        venue: draft.venue,
        date: draft.date,
        time: draft.time,
        seats: List.unmodifiable(draft.seats),
        quantity: draft.quantity,
        subtotal: draft.subtotal,
        convenienceFee: price.fee,
        gst: price.gst,
        discount: price.discount,
        totalAmount: price.total,
        status: TicketStatus.upcoming,
        createdAt: DateTime.now(),
        screen: draft.screen,
        showId: draft.showId,
        category: draft.category,
        fromStation: draft.fromStation,
        toStation: draft.toStation,
      );
      await _storage.saveBooking(user, booking);
      return booking;
    } finally {
      _pending.remove(id);
    }
  }

  static String generateBookingId() {
    return 'MT${_uuid.v4().substring(0, 8).toUpperCase()}';
  }

  static List<SeatModel> generateSeatsForShow(
    ShowModel show, {
    Set<String> reserved = const {},
  }) {
    final seats = <SeatModel>[];
    final layout = <String, int>{
      'A': 8,
      'B': 12,
      'C': 12,
      'D': 12,
      'E': 14,
      'F': 14,
      'G': 14,
      'H': 14,
      'I': 16,
      'J': 16,
      'K': 16,
      'L': 16,
    };

    double bookedRatio;
    switch (show.availability) {
      case ShowAvailability.available:
        bookedRatio = 0.2;
        break;
      case ShowAvailability.fastFilling:
        bookedRatio = 0.6;
        break;
      case ShowAvailability.almostFull:
        bookedRatio = 0.9;
        break;
    }

    layout.forEach((row, seatCount) {
      final category = _categoryForRow(row);
      final price = _priceForCategory(category, show);
      for (int i = 1; i <= seatCount; i++) {
        seats.add(
          SeatModel(
            id: '${show.id}_$row$i',
            row: row,
            number: i,
            category: category,
            price: price,
            isBooked:
                reserved.contains('$row$i') ||
                _isSeatBooked(show, row, i, bookedRatio),
          ),
        );
      }
    });
    return seats;
  }

  static bool _isSeatBooked(
    ShowModel show,
    String row,
    int number,
    double ratio,
  ) {
    final seed = show.id.codeUnits.fold<int>(0, (acc, code) => acc + code);
    final seatSeed = seed + row.codeUnitAt(0) * 31 + number * 17;
    return (seatSeed % 100) / 100 < ratio;
  }

  static SeatCategory _categoryForRow(String row) {
    if (row == 'A') return SeatCategory.recliner;
    if (['B', 'C', 'D'].contains(row)) return SeatCategory.premium;
    if (['E', 'F', 'G', 'H'].contains(row)) return SeatCategory.executive;
    return SeatCategory.normal;
  }

  static double _priceForCategory(SeatCategory category, ShowModel show) {
    switch (category) {
      case SeatCategory.recliner:
        return show.priceRecliner;
      case SeatCategory.premium:
        return show.pricePremium;
      case SeatCategory.executive:
        return show.priceExecutive;
      case SeatCategory.normal:
        return show.priceNormal;
    }
  }
}
