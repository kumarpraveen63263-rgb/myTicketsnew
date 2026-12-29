import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mytick/core/constants/app_constants.dart';
import 'package:mytick/data/models/offer_model.dart';
import 'package:mytick/data/models/show_model.dart';
import 'package:mytick/data/models/ticket_model.dart';
import 'package:mytick/data/repositories/booking_repository.dart';
import 'package:mytick/data/repositories/metro_repository.dart';
import 'package:mytick/data/repositories/offer_repository.dart';
import 'package:mytick/data/services/payment_service.dart';
import 'package:mytick/providers/auth_provider.dart';
import 'package:mytick/providers/booking_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

void main() {
  late Directory directory;
  final first = BookingRepository(owner: 'demo_first');
  final second = BookingRepository(owner: 'demo_second');

  Future<void> open() async {
    Hive.init(directory.path);
    await Hive.openBox(AppConstants.boxTickets);
    await Hive.openBox(AppConstants.boxAuth);
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('mytickets_test_');
    await open();
  });
  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  BookingDraft movie({bool expired = false}) => BookingDraft(
    type: BookingType.movie,
    referenceId: 'm001',
    showId: 'show-a',
    title: 'Movie',
    imageUrl: '',
    venue: 'Theatre',
    date: DateTime(2030, 1, 5),
    time: '8:00 PM',
    seats: ['A1', 'E1'],
    quantity: 2,
    subtotal: 580,
    expiresAt: DateTime.now().add(Duration(minutes: expired ? -1 : 10)),
  );
  BookingDraft event({int quantity = 2}) => BookingDraft(
    type: BookingType.event,
    referenceId: 'e001',
    title: 'Event',
    imageUrl: '',
    venue: 'Venue',
    date: DateTime(2030),
    time: '8:00 PM',
    seats: [],
    quantity: quantity,
    subtotal: 999.0 * quantity,
    capacity: 3,
    category: 'General',
  );
  BookingDraft metro({int quantity = 5}) {
    final route = MetroRepository().findRoute('Chennai Central', 'Guindy');
    return BookingDraft(
      type: BookingType.metro,
      referenceId: 'metro',
      title: 'Metro',
      imageUrl: '',
      venue: 'Blue',
      date: DateTime.now(),
      time: '10:00 AM',
      seats: [],
      quantity: quantity,
      subtotal: (route.fare * quantity).toDouble(),
      fromStation: 'Chennai Central',
      toStation: 'Guindy',
    );
  }

  test(
    'demo OTP requires the requested number and restores only the signed-in session',
    () async {
      final container = ProviderContainer();
      final auth = container.read(authProvider.notifier);
      expect(await auth.sendOtp('9000000001'), isTrue);
      expect(await auth.verifyOtp('9000000002', '123456'), isFalse);
      expect(await auth.verifyOtp('9000000001', '000000'), isFalse);
      expect(await auth.verifyOtp('9000000001', '123456'), isTrue);
      container.dispose();
      await Hive.close();
      await open();
      final restored = ProviderContainer();
      expect(restored.read(authProvider).user?.id, 'demo_9000000001');
      await restored.read(authProvider.notifier).logout();
      restored.dispose();
      final loggedOut = ProviderContainer();
      expect(loggedOut.read(authProvider).isLoggedIn, isFalse);
      loggedOut.dispose();
    },
  );

  test(
    'selection respects unavailable seats, selection state, price and limit',
    () {
      final show = ShowModel(
        id: 'test',
        movieId: 'm001',
        theatreId: 't1',
        date: DateTime(2030),
        time: '8:00 PM',
        screen: 'Screen 1',
        availability: ShowAvailability.available,
      );
      final notifier = SeatSelectionNotifier(
        show,
        'Movie',
        'Theatre',
        reserved: {'A1'},
      );
      addTearDown(notifier.dispose);
      final states = <SeatSelectionState>[];
      notifier.addListener(states.add);
      SeatSelectionState state() => states.last;
      final seats = state().seats;
      final booked = seats.firstWhere((s) => s.label == 'A1');
      expect(booked.isBooked, isTrue);
      notifier.toggleSeat(booked.id);
      expect(state().selectedSeats, isEmpty);
      final available = seats.where((s) => !s.isBooked).toList();
      for (final seat in available.take(10)) {
        notifier.toggleSeat(seat.id);
      }
      expect(notifier.toggleSeat(available[10].id), isNotNull);
      expect(state().selectedSeats.length, 10);
      expect(state().selectedSeats.every((s) => s.isSelected), isTrue);
      expect(
        state().subtotal,
        available.take(10).fold<double>(0, (value, s) => value + s.price),
      );
      notifier.toggleSeat(available.first.id);
      expect(state().selectedSeats.length, 9);
    },
  );

  test(
    'mixed seat totals, first movie coupon, QR, persistence and cancellation',
    () async {
      final price = BookingPrice(BookingType.movie, 2, 580, discount: 100);
      expect(price.fee, 60);
      expect(price.gst, 115.2);
      expect(price.total, 655.2);
      final ticket = await first.payDemo(
        movie(),
        coupon: ' first100 ',
        expectedTotal: price.total,
      );
      expect(ticket.demoQr, startsWith('MYTICKETS:DEMO:'));
      expect(second.reservedSeats('show-a'), {'A1', 'E1'});
      await Hive.close();
      await open();
      expect((await first.getById(ticket.id))!.toMap(), ticket.toMap());
      expect(await second.getAll(), isEmpty);
      expect(await second.getById(ticket.id), isNull);
      await expectLater(second.cancelBooking(ticket.id), throwsStateError);
      await expectLater(
        second.payDemo(movie(), expectedTotal: 755.2),
        throwsStateError,
      );
      await first.cancelBooking(ticket.id);
      expect((await first.getById(ticket.id))!.status, TicketStatus.cancelled);
      expect(second.reservedSeats('show-a'), isEmpty);
      await expectLater(first.cancelBooking(ticket.id), throwsStateError);
    },
  );

  test(
    'event quantity, category capacity, GST, percent discount and duplicate submission',
    () async {
      final draft = event();
      final payment = first.payDemo(
        draft,
        coupon: 'EVENT20',
        expectedTotal: 2028.84,
      );
      await expectLater(
        first.payDemo(draft, coupon: 'EVENT20', expectedTotal: 2028.84),
        throwsStateError,
      );
      final ticket = await payment;
      expect(ticket.discount, 399.6);
      expect(ticket.quantity, 2);
      expect(ticket.category, 'General');
      expect(ticket.totalAmount, 2028.84);
      await expectLater(
        first.payDemo(draft, coupon: 'EVENT20', expectedTotal: 2028.84),
        throwsStateError,
      );
      await expectLater(
        second.payDemo(event(), expectedTotal: 2428.44),
        throwsStateError,
      );
      expect(await first.getAll(), hasLength(1));
      expect(second.eventRemaining('e001', 'General', 3), 1);
    },
  );

  test(
    'metro fare scales by passengers with no tax or fee and valid interchange',
    () async {
      final draft = metro();
      final ticket = await first.payDemo(
        draft,
        coupon: 'METRO5',
        expectedTotal: 125,
      );
      expect(ticket.gst, 0);
      expect(ticket.convenienceFee, 0);
      expect(ticket.quantity, 5);
      expect(ticket.totalAmount, 125);
      expect(
        MetroRepository().findRoute('Koyambedu', 'Guindy').interchanges,
        1,
      );
      expect(
        () => MetroRepository().findRoute('Guindy', 'Guindy'),
        throwsArgumentError,
      );
      await expectLater(
        first.payDemo(metro(quantity: 7), expectedTotal: 210),
        throwsStateError,
      );
    },
  );

  test(
    'expired, invalid, ineligible and stale prices never produce tickets',
    () async {
      await expectLater(
        first.payDemo(movie(expired: true), expectedTotal: 755.2),
        throwsStateError,
      );
      await expectLater(
        first.payDemo(event(), coupon: 'FIRST100', expectedTotal: 2428.44),
        throwsStateError,
      );
      await expectLater(
        first.payDemo(event(), coupon: 'invalid', expectedTotal: 2428.44),
        throwsStateError,
      );
      await expectLater(
        first.payDemo(metro(quantity: 2), coupon: 'METRO5', expectedTotal: 35),
        throwsStateError,
      );
      await expectLater(
        first.payDemo(movie(), expectedTotal: 354),
        throwsStateError,
      );
      await expectLater(
        BookingRepository(owner: null).getAll(),
        throwsStateError,
      );
      final expired = OfferModel(
        id: 'test',
        title: '',
        description: '',
        imageUrl: '',
        discountText: '',
        code: 'FIRST100',
        expiresAt: DateTime(2000),
      );
      expect(OfferRepository().discountFor(expired, movie(), []), isNull);
      expect(await first.getAll(), isEmpty);
    },
  );

  test('demo builds block the gateway before invoking any plugin', () async {
    final result = await PaymentService().openCheckout(
      keyId: 'rzp_test_example',
      orderId: 'order_example',
      amountInPaise: 100,
      description: 'Test',
      phone: '',
    );
    expect(result.success, isFalse);
  });
}
