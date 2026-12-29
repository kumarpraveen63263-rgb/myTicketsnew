import 'dart:io';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mytick/app.dart';
import 'package:mytick/core/constants/app_constants.dart';
import 'package:mytick/core/router/app_router.dart';
import 'package:mytick/data/models/ticket_model.dart';
import 'package:mytick/data/repositories/movie_repository.dart';
import 'package:mytick/presentation/widgets/common/connectivity_banner.dart';
import 'package:mytick/presentation/widgets/ticket/qr_display_widget.dart';
import 'package:mytick/providers/booking_provider.dart';

import 'package:mytick/providers/auth_provider.dart';
import 'package:mytick/data/services/local_storage_service.dart';
import 'package:mytick/data/models/booking_model.dart';

// Keep Hive's file operations on the real event loop, outside the widget clock.
class _WidgetStorage extends LocalStorageService {
  final Zone ioZone;
  _WidgetStorage(this.ioZone);

  @override
  Future<void> saveSession({required String phone, required String name}) =>
      ioZone.run(() => super.saveSession(phone: phone, name: name));

  @override
  Future<void> saveBooking(String owner, BookingModel booking) =>
      ioZone.run(() => super.saveBooking(owner, booking));
}

void main() {
  late _WidgetStorage storage;
  setUp(() async {
    storage = _WidgetStorage(Zone.current);
    final directory = await Directory.systemTemp.createTemp('mytickets_ui_');
    final sdk = Platform.environment['FLUTTER_ROOT'];
    if (sdk != null) {
      final font = File(
        '$sdk/engine/src/flutter/txt/third_party/fonts/Roboto-Regular.ttf',
      );
      if (font.existsSync()) {
        final loader = FontLoader('Roboto')
          ..addFont(
            font.readAsBytes().then((bytes) => ByteData.sublistView(bytes)),
          );
        await loader.load();
      }
    }
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    Hive.init(directory.path);
    for (final box in [
      AppConstants.boxAuth,
      AppConstants.boxTickets,
      AppConstants.boxSettings,
      AppConstants.boxSearch,
      AppConstants.boxFavourites,
    ]) {
      await Hive.openBox(box);
    }
    await Hive.box(AppConstants.boxAuth).put('hasSeenOnboarding', true);
  });
  testWidgets(
    'demo login, movie, event and metro checkout, tickets and cancellation',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
        overrides: [
          localStorageServiceProvider.overrideWithValue(storage),
          isConnectedProvider.overrideWith((ref) => Stream.value(false)),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MyTicketsApp(),
        ),
      );
      Future<void> settle() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.takeException(), isNull);
      }

      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pump();
        await tester.tap(target);
        await settle();
      }

      Future<void> checkout(BookingType type) async {
        final draft = container.read(bookingDraftProvider)!;
        expect(draft.type, type);
        final total = BookingPrice(type, draft.quantity, draft.subtotal).total;
        await tap(find.textContaining('Demo pay'));
        final ticket = container.read(lastBookingProvider)!;
        expect(ticket.totalAmount, total);
        expect(
          tester.widget<QrDisplayWidget>(find.byType(QrDisplayWidget)).data,
          ticket.demoQr,
        );
        await tester.scrollUntilVisible(
          find.text('My Tickets'),
          350,
          scrollable: find.byType(Scrollable).first,
        );
        await tap(find.text('My Tickets'));
        expect(find.text(ticket.title), findsOneWidget);
      }

      await settle();
      AppRouter.router.go('/home/tickets');
      await settle();
      expect(find.text('Get demo OTP'), findsOneWidget);
      await tester.enterText(find.byType(EditableText), '9000000001');
      await tap(find.text('Get demo OTP'));
      await tester.enterText(find.byType(EditableText), '123456');
      await settle();
      await tap(find.text('Movies').last);
      await tap(find.text('Kalki 2898 AD').first);
      await tap(find.text('Book Tickets'));
      await tap(find.text('10:00 AM').first);
      final movie = await tester.runAsync(
        () => MovieRepository().getById('m001'),
      );
      final show = movie!.theatres.first.shows.first;
      final seats = container
          .read(
            seatSelectionProvider((
              show: show,
              movieTitle: movie.title,
              theatreName: movie.theatres.first.name,
            )),
          )
          .seats;
      await tap(find.byKey(ValueKey(seats.firstWhere((s) => !s.isBooked).id)));
      await tap(find.text('Proceed to Checkout (1)'));
      await checkout(BookingType.movie);

      AppRouter.router.go('/events/list');
      await settle();
      await tap(find.text('Anirudh Live in Concert').first);
      await tester.scrollUntilVisible(
        find.text('Gold').first,
        350,
        scrollable: find.byType(Scrollable).first,
      );
      await tap(find.text('Gold').first);
      await tap(find.byIcon(Icons.add_rounded));
      await tap(find.textContaining('Book Tickets'));
      expect(container.read(bookingDraftProvider)!.subtotal, 4998);
      await checkout(BookingType.event);

      AppRouter.router.go('/metro');
      await settle();
      await tap(find.text('Select station').first);
      await tap(find.text('Chennai Central').first);
      await tap(find.text('Select station'));
      await tap(find.text('Guindy').first);
      await tap(find.text('Check Route'));
      await tester.scrollUntilVisible(
        find.byIcon(Icons.add_rounded),
        350,
        scrollable: find.byType(Scrollable).first,
      );
      await tap(find.byIcon(Icons.add_rounded));
      await tap(find.textContaining('Book Tickets'));
      expect(container.read(bookingDraftProvider)!.subtotal, 60);
      await checkout(BookingType.metro);
      await tap(find.text('Chennai Central → Guindy'));
      await tester.scrollUntilVisible(
        find.text('Cancel demo ticket'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tap(find.text('Cancel demo ticket'));
      await tap(find.text('Cancel ticket'));
      expect(find.byType(QrDisplayWidget), findsNothing);
      expect(find.text('Cancelled'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await tester.pump(const Duration(seconds: 10));
    },
  );
}
