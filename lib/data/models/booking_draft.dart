import 'package:uuid/uuid.dart';
import '../../core/constants/app_constants.dart';
import 'ticket_model.dart';

class BookingDraft {
  final BookingType type;
  final String referenceId;
  final String title;
  final String imageUrl;
  final String venue;
  final DateTime date;
  final String time;
  final List<String> seats;
  final int quantity;
  final double subtotal;
  final String? showId;
  final DateTime? expiresAt;
  final String? category;
  final int? capacity;
  final String? screen;
  final String? fromStation;
  final String? toStation;

  final String id = const Uuid().v4();

  BookingDraft({
    required this.type,
    required this.referenceId,
    required this.title,
    required this.imageUrl,
    required this.venue,
    required this.date,
    required this.time,
    required this.seats,
    required this.quantity,
    required this.subtotal,
    this.showId,
    this.expiresAt,
    this.category,
    this.capacity,
    this.screen,
    this.fromStation,
    this.toStation,
  });
}

class BookingPrice {
  final double fee;
  final double gst;
  final double discount;
  final double total;

  const BookingPrice._(this.fee, this.gst, this.discount, this.total);

  factory BookingPrice(
    BookingType type,
    int quantity,
    double subtotal, {
    double discount = 0,
  }) {
    final fee = type == BookingType.metro
        ? 0.0
        : quantity * AppConstants.convenienceFeePerTicket;
    final base = (subtotal * 100).round() + (fee * 100).round();
    final tax = type == BookingType.metro
        ? 0
        : (base * AppConstants.gstRate).round();
    final saving = (discount * 100).round().clamp(0, (subtotal * 100).round());
    return BookingPrice._(
      fee,
      tax / 100,
      saving / 100,
      (base + tax - saving) / 100,
    );
  }
}
