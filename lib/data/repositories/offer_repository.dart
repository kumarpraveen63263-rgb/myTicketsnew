import '../models/offer_model.dart';
import '../models/booking_draft.dart';
import '../models/booking_model.dart';
import '../models/ticket_model.dart';

class OfferRepository {
  static final List<OfferModel> _offers = [
    OfferModel(
      id: 'o001',
      title: 'Flat ₹100 Off',
      description: 'On your first movie booking with MyTickets',
      imageUrl: 'https://picsum.photos/seed/offer1/400/240',
      discountText: '₹100 OFF',
      code: 'FIRST100',
      expiresAt: DateTime.now().add(const Duration(hours: 30)),
    ),
    OfferModel(
      id: 'o002',
      title: '20% Off on Events',
      description: 'Valid on all concert and comedy show bookings',
      imageUrl: 'https://picsum.photos/seed/offer2/400/240',
      discountText: '20% OFF',
      code: 'EVENT20',
      expiresAt: DateTime.now().add(const Duration(days: 5)),
    ),
    OfferModel(
      id: 'o003',
      title: 'Metro Combo Saver',
      description: 'Book at least 5 passengers and save ₹25 instantly',
      imageUrl: 'https://picsum.photos/seed/offer3/400/240',
      discountText: '₹25 OFF',
      code: 'METRO5',
      expiresAt: DateTime.now().add(const Duration(hours: 20)),
    ),
    OfferModel(
      id: 'o004',
      title: 'Weekend Movie Bonanza',
      description: 'Extra 15% off on weekend shows above ₹300',
      imageUrl: 'https://picsum.photos/seed/offer4/400/240',
      discountText: '15% OFF',
      code: 'WEEKEND15',
      expiresAt: DateTime.now().add(const Duration(days: 3)),
    ),
  ];

  Future<List<OfferModel>> getAll() async {
    await Future.delayed(const Duration(milliseconds: 300));
    return _offers;
  }

  Future<OfferModel?> validateCode(String code) async {
    final normalized = code.trim().toUpperCase();
    for (final offer in _offers) {
      if (offer.code == normalized && offer.expiresAt.isAfter(DateTime.now())) {
        return offer;
      }
    }
    return null;
  }

  double? discountFor(
    OfferModel offer,
    BookingDraft draft,
    List<BookingModel> history,
  ) {
    if (!offer.expiresAt.isAfter(DateTime.now())) return null;
    final active = history.where((b) => b.status != TicketStatus.cancelled);
    final movie = draft.type == BookingType.movie;
    switch (offer.code) {
      case 'FIRST100':
        if (movie && !active.any((b) => b.type == BookingType.movie)) {
          return 100;
        }
      case 'EVENT20':
        if (draft.type == BookingType.event) return draft.subtotal * 0.2;
      case 'METRO5':
        if (draft.type == BookingType.metro && draft.quantity >= 5) return 25;
      case 'WEEKEND15':
        if (movie &&
            draft.date.weekday >= DateTime.saturday &&
            draft.subtotal > 300) {
          return draft.subtotal * 0.15;
        }
    }
    return null;
  }
}
