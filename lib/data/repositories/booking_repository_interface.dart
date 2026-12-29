import '../models/booking_model.dart';
import '../models/ticket_model.dart';

/// Clean abstract contract for Booking Repository.
/// Enables seamless swapping between production backend and offline/demo implementations.
abstract class BookingRepositoryInterface {
  Future<List<BookingModel>> getAll();
  Future<List<BookingModel>> getByStatus(TicketStatus status);
  Future<BookingModel?> getById(String id);
  Future<void> cancelBooking(String id);
}
