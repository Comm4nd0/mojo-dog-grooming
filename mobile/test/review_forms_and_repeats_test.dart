/// The December 2026 review: typing thrown away, saves that failed without a
/// word, repeat bookings, and invoicing the same booking twice.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mojo_app/models/models.dart';
import 'package:mojo_app/screens/staff/client_form_screen.dart';
import 'package:mojo_app/screens/staff/dog_form_screen.dart';
import 'package:mojo_app/screens/staff/invoices_screen.dart';
import 'package:mojo_app/screens/staff/repeat_bookings_screen.dart';
import 'package:mojo_app/screens/staff/services_screen.dart';
import 'package:mojo_app/screens/staff/todos_screen.dart';
import 'package:mojo_app/screens/staff/visit_record_screen.dart';
import 'package:mojo_app/services/api_client.dart';
import 'package:mojo_app/services/data_service.dart';
import 'package:mojo_app/services/service_locator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<({String method, String path, Object? body})> sent;
  late Map<String, Object? Function(http.Request)> routes;

  http.Response json(Object? value, [int status = 200]) =>
      http.Response(jsonEncode(value), status, headers: {'content-type': 'application/json'});

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (_) async => null,
    );
    sent = [];
    routes = {};
    await getIt.reset();
    getIt.registerSingleton<DataService>(DataService(ApiClient(
      baseUrl: 'https://test/api',
      httpClient: MockClient((request) async {
        final path = request.url.path.replaceFirst('/api', '');
        if (request.method != 'GET') {
          sent.add((
            method: request.method,
            path: path,
            body: request.body.isEmpty ? null : jsonDecode(request.body),
          ));
        }
        final answer = routes['${request.method} $path']?.call(request);
        if (answer is http.Response) return answer;
        if (answer != null) return json(answer);
        return json(request.method == 'GET' ? <dynamic>[] : <String, dynamic>{});
      }),
    )));
  });
  tearDown(getIt.reset);

  /// Opens [screen] on top of a plain page, so there is somewhere to go back to.
  Future<void> open(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(1200, 3600);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () =>
                Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => screen)),
            child: const Text('OPEN'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('OPEN'));
    await tester.pumpAndSettle();
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  group('Leaving a form', () {
    final forms = <String, (Widget Function(), String)>{
      'client': (() => const ClientFormScreen(), 'First name'),
      'dog': (() => const DogFormScreen(), 'Name'),
      'visit': (
        () => const VisitRecordScreen(dogId: 3, dogName: 'Bunny', visitType: 'GROOM'),
        'Health check',
      ),
    };

    for (final MapEntry(key: name, value: (build, _)) in forms.entries) {
      testWidgets('$name: nothing typed, nothing asked', (tester) async {
        await open(tester, build());
        await back(tester);
        expect(find.text('Leave without saving?'), findsNothing);
        expect(find.text('OPEN'), findsOneWidget);
      });

      testWidgets('$name: something typed is asked about and kept', (tester) async {
        await open(tester, build());
        await tester.enterText(find.byType(TextFormField).first, '12');
        await tester.pump();

        await back(tester);
        expect(find.text('Leave without saving?'), findsOneWidget);
        await tester.tap(find.text('KEEP EDITING'));
        await tester.pumpAndSettle();
        expect(find.text('12'), findsOneWidget);

        await back(tester);
        await tester.tap(find.text('LEAVE'));
        await tester.pumpAndSettle();
        expect(find.text('OPEN'), findsOneWidget);
        expect(sent, isEmpty);
      });
    }

    testWidgets('saving is not leaving', (tester) async {
      routes['POST /clients/'] = (_) => json({'id': 5, 'first_name': 'Ann', 'last_name': 'Lee'}, 201);
      await open(tester, const ClientFormScreen());
      for (final (label, value) in [('Client UID', 'MOJO-5'), ('First name', 'Ann'), ('Last name', 'Lee')]) {
        final box = find.ancestor(
          of: find.textContaining(label), matching: find.byType(TextFormField));
        await tester.enterText(box.first, value);
      }
      await tester.pump();
      await tester.tap(find.text('SAVE').first);
      await tester.pumpAndSettle();
      expect(sent.single.path, '/clients/');
      expect(find.text('Leave without saving?'), findsNothing);
      expect(find.text('OPEN'), findsOneWidget);
    });
  });

  group('A save that fails says so', () {
    testWidgets('a to-do that would not delete comes back', (tester) async {
      routes['GET /todos/'] = (_) => [{'id': 1, 'text': 'Order shampoo', 'is_done': false}];
      routes['DELETE /todos/1/'] = (_) => json({'detail': 'Server error'}, 500);
      await open(tester, const TodosScreen());
      await tester.drag(find.text('Order shampoo'), const Offset(-900, 0));
      await tester.pumpAndSettle();
      expect(find.textContaining('Not saved.'), findsOneWidget);
      expect(find.text('Order shampoo'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a price that is not a price is refused out loud', (tester) async {
      routes['GET /settings/'] = (_) => <String, dynamic>{};
      await open(tester, const ServicesScreen());
      await tester.tap(find.text('What it costs'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'fifteen');
      await tester.tap(find.text('SAVE'));
      await tester.pumpAndSettle();
      expect(find.textContaining('needs to be a price'), findsOneWidget);
      expect(sent, isEmpty);
    });
  });

  group('Repeat bookings', () {
    Map<String, dynamic> series([Map<String, dynamic> over = const {}]) => {
          'id': 4, 'dog': 3, 'dog_name': 'Bunny', 'client_name': 'Ann Lee',
          'interval_weeks': 6, 'preferred_time': '09:30:00', 'duration_minutes': null,
          'services': [2, 1], 'services_detail': [{'id': 1, 'name': 'Full Groom'}],
          'end_date': null, 'next_date': '2027-01-11', 'active': true, 'notes': 'Muzzle',
          ...over,
        };

    test('the wire is read as it is', () {
      final row = RepeatBooking.fromJson(series());
      expect((row.hour, row.minute), (9, 30));
      expect(row.durationMinutes, isNull, reason: 'worked out, not zero');
      expect(row.nextDate, DateTime(2027, 1, 11));
      expect(row.everyLabel, 'Every 6 weeks');
      expect(RepeatBooking.fromJson(series({'interval_weeks': 1})).everyLabel, 'Every week');
    });

    testWidgets('lists the running ones only', (tester) async {
      routes['GET /booking-series/'] = (_) => [
            series(),
            series({'id': 5, 'dog_name': 'Teddy', 'active': false}),
          ];
      await open(tester, const RepeatBookingsScreen());
      expect(find.text('Bunny'), findsOneWidget);
      expect(find.textContaining('Every 6 weeks'), findsOneWidget);
      expect(find.text('Teddy'), findsNothing);
    });

    testWidgets('sends only what changed, and says what it did', (tester) async {
      routes['GET /booking-series/4/'] = (_) => series();
      routes['PATCH /booking-series/4/'] = (_) => series({'removed': 4, 'made': 4});
      await open(tester, const RepeatBookingFormScreen(seriesId: 4));
      await tester.enterText(find.byType(TextFormField).last, 'Muzzle on');
      await tester.tap(find.text('SAVE CHANGES'));
      await tester.pumpAndSettle();
      expect(sent.single.body, {'notes': 'Muzzle on'});
      expect(find.text('Saved. 4 bookings replaced with 4.'), findsOneWidget);
    });

    testWidgets('looking and saving sends nothing', (tester) async {
      routes['GET /booking-series/4/'] = (_) => series();
      await open(tester, const RepeatBookingFormScreen(seriesId: 4));
      await tester.tap(find.text('SAVE CHANGES'));
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
    });

    testWidgets('stopping one asks first and names what is left', (tester) async {
      routes['GET /booking-series/4/'] = (_) => series();
      routes['PATCH /booking-series/4/'] =
          (_) => series({'active': false, 'removed': 3, 'made': 0});
      await open(tester, const RepeatBookingFormScreen(seriesId: 4));
      await tester.tap(find.text('STOP REPEATING'));
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      await tester.tap(find.text('STOP'));
      await tester.pumpAndSettle();
      expect(sent.single.body, {'active': false});
      expect(find.textContaining('3 bookings taken out of the diary. One is still booked for'),
          findsOneWidget);
    });

    test('setting one up sends the length and the services', () async {
      routes['POST /booking-series/'] = (_) => json(series(), 201);
      final data = getIt<DataService>();
      Future<void> make({int? minutes, List<int> services = const []}) => data.createBookingSeries(
            dogId: 3, intervalWeeks: 6, startDate: DateTime(2027, 1, 11), preferredTime: '09:30',
            durationMinutes: minutes, serviceIds: services);
      await make(minutes: 45, services: [2]);
      await make();
      expect(sent.first.body, allOf(containsPair('duration_minutes', 45), containsPair('services', [2])));
      expect((sent.last.body! as Map).containsKey('duration_minutes'), isFalse,
          reason: 'left alone means the dog’s own time, not a figure');
    });
  });

  testWidgets('grooms with no invoice are listed and open their card', (tester) async {
    routes['GET /settings/'] = (_) => <String, dynamic>{};
    routes['GET /groom-sessions/'] = (request) => request.url.queryParameters['uninvoiced'] == '1'
        ? [
            {
              'id': 9, 'dog': 3, 'dog_name': 'Bunny', 'started_at': '2026-12-20T09:00:00Z',
              'visit_type': 'GROOM', 'invoice_state': 'AWAITING_CARD',
            },
          ]
        : <dynamic>[];
    await open(tester, const InvoicesScreen());
    await tester.tap(find.text('1 groom with no invoice yet'));
    await tester.pumpAndSettle();
    expect(find.text('Groom card not finished'), findsOneWidget);
    await tester.tap(find.textContaining('Bunny,'));
    await tester.pumpAndSettle();
    expect(find.byType(VisitRecordScreen), findsOneWidget);
  });
}
