import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/constants/app_constants.dart';
import '../data/models/booking_model.dart';
import '../data/models/seat_model.dart';
import '../data/models/show_model.dart';
import '../data/models/booking_draft.dart';
import 'auth_provider.dart';
import '../data/repositories/booking_repository.dart';

export '../data/models/booking_draft.dart';

final bookingRepositoryProvider = Provider<BookingRepository>(
  (ref) => BookingRepository(
    owner: ref.watch(authProvider.select((s) => s.user?.id)),
    storage: ref.watch(localStorageServiceProvider),
  ),
);

// ---------------- Seat selection ----------------

class SeatSelectionState {
  final ShowModel show;
  final String movieTitle;
  final String theatreName;
  final List<SeatModel> seats;
  final Set<String> selectedIds;
  final DateTime expiresAt;
  final Duration remaining;
  final bool expired;

  const SeatSelectionState({
    required this.show,
    required this.movieTitle,
    required this.theatreName,
    required this.seats,
    required this.expiresAt,
    this.selectedIds = const {},
    this.remaining = const Duration(minutes: AppConstants.seatHoldMinutes),
    this.expired = false,
  });

  List<SeatModel> get selectedSeats =>
      seats.where((s) => selectedIds.contains(s.id)).toList();

  double get subtotal => selectedSeats.fold(0.0, (sum, s) => sum + s.price);

  SeatSelectionState copyWith({
    List<SeatModel>? seats,
    Set<String>? selectedIds,
    Duration? remaining,
    bool? expired,
  }) {
    return SeatSelectionState(
      show: show,
      movieTitle: movieTitle,
      theatreName: theatreName,
      seats: seats ?? this.seats,
      expiresAt: expiresAt,
      selectedIds: selectedIds ?? this.selectedIds,
      remaining: remaining ?? this.remaining,
      expired: expired ?? this.expired,
    );
  }
}

class SeatSelectionNotifier extends StateNotifier<SeatSelectionState> {
  Timer? _timer;

  SeatSelectionNotifier(
    ShowModel show,
    String movieTitle,
    String theatreName, {
    Set<String> reserved = const {},
  }) : super(
         SeatSelectionState(
           show: show,
           movieTitle: movieTitle,
           theatreName: theatreName,
           expiresAt: DateTime.now().add(
             const Duration(minutes: AppConstants.seatHoldMinutes),
           ),
           seats: BookingRepository.generateSeatsForShow(
             show,
             reserved: reserved,
           ),
         ),
       ) {
    _startTimer();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      final newRemaining = state.expiresAt.difference(DateTime.now());
      if (newRemaining.isNegative || newRemaining.inSeconds == 0) {
        state = state.copyWith(remaining: Duration.zero, expired: true);
        timer.cancel();
      } else {
        state = state.copyWith(remaining: newRemaining);
      }
    });
  }

  String? toggleSeat(String seatId) {
    final seat = state.seats.firstWhere((s) => s.id == seatId);
    if (state.expired || !DateTime.now().isBefore(state.expiresAt)) {
      return 'Selection expired';
    }
    if (seat.isBooked) return null;

    final selected = {...state.selectedIds};
    if (selected.contains(seatId)) {
      selected.remove(seatId);
    } else {
      if (selected.length >= AppConstants.maxSeatsPerBooking) {
        return 'You can select up to ${AppConstants.maxSeatsPerBooking} seats only';
      }
      selected.add(seatId);
    }
    state = state.copyWith(
      selectedIds: selected,
      seats: state.seats
          .map((s) => s.copyWith(isSelected: selected.contains(s.id)))
          .toList(),
    );
    return null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

final seatSelectionProvider = StateNotifierProvider.autoDispose
    .family<
      SeatSelectionNotifier,
      SeatSelectionState,
      ({ShowModel show, String movieTitle, String theatreName})
    >(
      (ref, args) => SeatSelectionNotifier(
        args.show,
        args.movieTitle,
        args.theatreName,
        reserved: ref
            .watch(bookingRepositoryProvider)
            .reservedSeats(args.show.id),
      ),
    );

// ---------------- Booking draft (carried into checkout) ----------------

class BookingDraftNotifier extends StateNotifier<BookingDraft?> {
  BookingDraftNotifier() : super(null);

  void set(BookingDraft draft) => state = draft;
  void clear() => state = null;
}

final bookingDraftProvider =
    StateNotifierProvider<BookingDraftNotifier, BookingDraft?>((ref) {
      ref.watch(bookingRepositoryProvider);
      return BookingDraftNotifier();
    });

// ---------------- Checkout ----------------

final selectedPaymentMethodProvider = StateProvider<String>((ref) => 'UPI');

final lastBookingProvider = StateProvider<BookingModel?>((ref) {
  ref.watch(bookingRepositoryProvider);
  return null;
});

// ---------------- My Tickets ----------------

final allBookingsProvider = FutureProvider.autoDispose<List<BookingModel>>((
  ref,
) {
  final repo = ref.watch(bookingRepositoryProvider);
  final timer = Timer.periodic(
    const Duration(minutes: 1),
    (_) => ref.invalidateSelf(),
  );
  ref.onDispose(timer.cancel);
  return repo.getAll();
});

final bookingByIdProvider = FutureProvider.autoDispose
    .family<BookingModel?, String>((ref, id) async {
      final bookings = await ref.watch(allBookingsProvider.future);
      for (final booking in bookings) {
        if (booking.id == id) return booking;
      }
      return null;
    });
