/// Bugs found by the December 2026 review, pinned by the way each went wrong.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mojo_app/constants/app_colors.dart';
import 'package:mojo_app/models/models.dart';
import 'package:mojo_app/screens/staff/booking_form_screen.dart';
import 'package:mojo_app/services/api_client.dart';
import 'package:mojo_app/services/data_service.dart';
import 'package:mojo_app/services/groom_timer_service.dart';
import 'package:mojo_app/services/service_locator.dart';

const _json = {'content-type': 'application/json'};

Map<String, dynamic> _page(List<dynamic> rows) =>
    {'count': rows.length, 'next': null, 'previous': null, 'results': rows};

Map<String, dynamic> _booking(int id, String dog, DateTime start, DateTime end,
        {int? group, List<String> companions = const []}) =>
    {
      'id': id, 'dog': id, 'dog_name': dog, 'client_id': 1, 'client_name': 'Bob Brown',
      'start_at': start.toUtc().toIso8601String(), 'end_at': end.toUtc().toIso8601String(),
      'duration_minutes': end.difference(start).inMinutes,
      'booking_type': 'ADHOC', 'service_type': 'GROOM', 'status': 'BOOKED',
      'services': <int>[], 'notes': '', 'group': group, 'group_dog_names': companions,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Booking form', () {
    late List<http.Request> writes;

    setUp(() {
      writes = [];
      final api = ApiClient(
        baseUrl: 'http://test/api',
        httpClient: MockClient((request) async {
          final path = request.url.path;
          if (request.method != 'GET' && !path.endsWith('/check/')) writes.add(request);
          Object body = _page(const []);
          if (path.endsWith('/check/')) body = {'warnings': <dynamic>[]};
          if (path.contains('/booking-groups/')) {
            body = {'id': 7, 'appointments': <dynamic>[], 'warnings': <dynamic>[]};
          } else if (request.method == 'PATCH') {
            body = _booking(1, 'Rolo', DateTime(2027, 3, 1, 9), DateTime(2027, 3, 1, 13));
          } else if (path.endsWith('/dogs/')) {
            body = _page([
              for (final (id, name) in const [(1, 'Rolo'), (2, 'Tank')])
                {'id': id, 'name': name, 'client': 1, 'client_name': 'Bob Brown',
                 'is_active': true, 'effective_groom_minutes': 90},
            ]);
          }
          return http.Response(jsonEncode(body), 200, headers: _json);
        }),
      );
      getIt.registerSingleton<ApiClient>(api);
      getIt.registerSingleton<DataService>(DataService(api));
    });
    tearDown(getIt.reset);

    Future<void> pump(WidgetTester tester, Widget form) async {
      tester.view.physicalSize = const Size(420, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(theme: AppColors.lightTheme(), home: form));
      await tester.pumpAndSettle();
    }

    testWidgets('a gap tapped at two opens at two', (tester) async {
      await pump(tester, BookingFormScreen(
        initialDate: DateTime(2027, 3, 1),
        initialTime: const TimeOfDay(hour: 14, minute: 0),
      ));
      expect(find.textContaining('2:00 PM'), findsWidgets);
      expect(find.textContaining('9:00 AM'), findsNothing);
    });

    testWidgets('with no time given it opens at nine, whatever time it is now', (tester) async {
      await pump(tester, BookingFormScreen(initialDate: DateTime(2027, 3, 1, 16, 42)));
      expect(find.textContaining('9:00 AM'), findsWidgets);
      expect(find.textContaining('4:42 PM'), findsNothing);
    });

    testWidgets('a later start moves the whole visit once, before the dog itself', (tester) async {
      final start = DateTime(2027, 3, 1, 9);
      await pump(tester, BookingFormScreen(
        initialDate: start,
        appointment: Appointment.fromJson(_booking(
          1, 'Rolo', start, start.add(const Duration(hours: 4)), group: 7, companions: ['Tank'],
        )),
      ));

      // Ten o'clock instead of nine, typed into the time picker.
      await tester.tap(find.textContaining('9:00 AM').first);
      await tester.pumpAndSettle();
      if (find.byIcon(Icons.keyboard_outlined).evaluate().isNotEmpty) {
        await tester.tap(find.byIcon(Icons.keyboard_outlined));
        await tester.pumpAndSettle();
      }
      await tester.enterText(
        find.descendant(of: find.byType(Dialog), matching: find.byType(TextField)).first, '10',
      );
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('SAVE').last);
      await tester.pumpAndSettle();

      expect(writes.map((w) => w.url.path).toList(),
          ['/api/booking-groups/7/', '/api/appointments/1/']);
      final visit = jsonDecode(writes.first.body) as Map<String, dynamic>;
      expect(visit['anchor'], 1);
      expect(DateTime.parse(visit['start_at'] as String).toLocal(), DateTime(2027, 3, 1, 10));
      // The length did not change, so no end is sent: each dog keeps its own.
      expect(visit.containsKey('end_at'), isFalse);
    });

    testWidgets('a note on its own leaves the rest of the visit alone', (tester) async {
      final start = DateTime(2027, 3, 1, 9);
      await pump(tester, BookingFormScreen(
        initialDate: start,
        appointment: Appointment.fromJson(_booking(
          1, 'Rolo', start, start.add(const Duration(hours: 4)), group: 7, companions: ['Tank'],
        )),
      ));
      await tester.tap(find.textContaining('SAVE').last);
      await tester.pumpAndSettle();
      expect(writes.map((w) => w.url.path).toList(), ['/api/appointments/1/']);
    });
  });

  group('The date a groom is filed under', () {
    late Map<String, String> stored;

    setUp(() {
      stored = {};
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async {
          final arguments = (call.arguments as Map?) ?? const {};
          if (call.method == 'read') return stored[arguments['key']];
          if (call.method == 'write') {
            stored[arguments['key'] as String] = arguments['value'] as String;
          }
          return null;
        },
      );
    });

    final weeksAgo = DateTime.now().subtract(const Duration(days: 20));

    Future<GroomTimerService> withSession({
      Map<String, int> elapsed = const {},
      Map<String, dynamic> draft = const {},
    }) async {
      stored['mojo_groom_timer'] = jsonEncode({
        'sessions': [
          {
            'dogId': 1, 'dogName': 'Teddy', 'clientReference': 'ref',
            'startedAt': weeksAgo.toIso8601String(), 'elapsed': elapsed, 'manual': <String>[],
            if (draft.isNotEmpty) 'draft': draft,
          },
        ],
      });
      final timer = GroomTimerService();
      await timer.restore();
      addTearDown(timer.dispose);
      return timer;
    }

    bool isNow(DateTime at) => DateTime.now().difference(at).inMinutes.abs() < 1;

    test('looking at the timer weeks earlier does not date the groom', () async {
      final timer = await withSession();
      timer.openFor(dogId: 1, dogName: 'Teddy');
      timer.toggle(1, 'PREP');
      expect(isNow(timer.sessionFor(1)!.startedAt), isTrue);
    });

    test('a groom started today is today, whatever was left on the clock', () async {
      final timer = await withSession(elapsed: {'PREP': 5});
      timer.toggle(1, 'WASH');
      expect(isNow(timer.sessionFor(1)!.startedAt), isTrue);
    });

    test('a groom timed another day and only written up now keeps its day', () async {
      final timer = await withSession(elapsed: {'PREP': 3600});
      timer.openFor(dogId: 1, dogName: 'Teddy');
      timer.setMinutes(1, 'CLIP', 20);
      expect(timer.sessionFor(1)!.startedAt, weeksAgo);
    });

    test('a card filled in that day keeps its day too', () async {
      final timer = await withSession(draft: {'health_check_notes': 'Lump on left side'});
      timer.openFor(dogId: 1, dogName: 'Teddy');
      expect(timer.sessionFor(1)!.startedAt, weeksAgo);
    });

    test('pausing and carrying on the same day does not move the start', () async {
      final timer = await withSession();
      timer.openFor(dogId: 1, dogName: 'Teddy');
      timer.setMinutes(1, 'PREP', 10);
      final began = timer.sessionFor(1)!.startedAt;
      timer.toggle(1, 'WASH');
      timer.toggle(1, 'WASH');
      timer.toggle(1, 'DRY');
      expect(timer.sessionFor(1)!.startedAt, began);
    });
  });

  group('An intake form for somebody already on file', () {
    test('says who it is for and which dogs are known', () {
      final form = IntakeSubmission.fromJson({
        'id': 1, 'first_name': 'Al', 'email': 'a@example.com', 'client': 4,
        'client_name': 'Alice Archer', 'dogs': [{'name': 'Biscuit'}, {'name': 'Waffle'}],
        'dogs_on_file': [true, false],
      });
      expect(form.isForExistingClient, isTrue);
      expect(form.isOnFile(0), isTrue);
      expect(form.isOnFile(1), isFalse);
      // An older server sends neither, and that is somebody new.
      expect(IntakeSubmission.fromJson({'id': 2, 'first_name': 'Al', 'email': ''})
          .isForExistingClient, isFalse);
    });

    test('approving says where answers that differed went', () {
      final applied = IntakeApplied.fromJson({
        'dogs_added': ['Waffle'], 'dogs_updated': ['Biscuit'], 'answers_in_notes': 2,
      });
      expect(
        applied.describe('Alice Archer', existing: true),
        'Alice Archer updated. New: Waffle. 2 answers differed from your record, so they '
        'are in the general notes for Biscuit.',
      );
      expect(const IntakeApplied().describe('Carol', existing: false), 'Carol added.');
    });
  });
}
