import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:mojo_app/constants/app_colors.dart';
import 'package:mojo_app/models/models.dart';
import 'package:mojo_app/screens/staff/groom_timer_screen.dart';
import 'package:mojo_app/services/api_client.dart';
import 'package:mojo_app/services/data_service.dart';
import 'package:mojo_app/services/groom_timer_service.dart';
import 'package:mojo_app/services/service_locator.dart';
import 'package:mojo_app/widgets/booking_notes.dart';
import 'package:mojo_app/widgets/calendar/appointment_block.dart';
import 'package:mojo_app/widgets/calendar/timeline_layout.dart';
import 'package:mojo_app/widgets/calendar/timeline_metrics.dart';

/// Jess: *"just added a note to check one of their groins … will it come up
/// and show me the notes? If not would we be able to add a pop up for when the
/// groom is"*. Two dogs, one visit, and the note is on only one of them.
Map<String, dynamic> booking(
  int id,
  int dog,
  String name, {
  String notes = '',
  int? group,
  String status = 'BOOKED',
  int minutes = 120,
}) {
  final start = DateTime(2026, 12, 20, 9, 30);
  return {
    'id': id,
    'dog': dog,
    'dog_name': name,
    'client_id': 1,
    'client_name': 'Sam Owner',
    'start_at': start.toIso8601String(),
    'end_at': start.add(Duration(minutes: minutes)).toIso8601String(),
    'duration_minutes': minutes,
    'status': status,
    'notes': notes,
    'group': group,
  };
}

void main() {
  tearDown(getIt.reset);

  group('which notes come up', () {
    List<String> notes(List<Map<String, dynamic>> rows, int dogId) => [
          for (final b in notesForGroom(rows.map(Appointment.fromJson).toList(), dogId))
            b.notes,
        ];

    test("a visit's note comes up whichever dog goes first", () {
      final rows = [
        booking(1, 1, 'Biscuit', group: 7),
        booking(2, 2, 'Teddy', group: 7, notes: 'Check groin'),
      ];
      expect(notes(rows, 1), ['Check groin']);
      expect(notes(rows, 2), ['Check groin']);
    });

    test("this dog's own note leads", () {
      expect(
        notes([
          booking(1, 1, 'Biscuit', group: 7, notes: 'his'),
          booking(2, 2, 'Teddy', group: 7, notes: 'theirs'),
        ], 2),
        ['theirs', 'his'],
      );
    });

    test("somebody else's note does not, grouped or not", () {
      final rows = [
        booking(1, 1, 'Biscuit', group: 7),
        booking(2, 2, 'Teddy', group: 8, notes: 'another visit'),
        booking(3, 3, 'Bunny', notes: 'on her own'),
      ];
      expect(notes(rows, 1), isEmpty);
      // Two bookings with no visit are not a visit with each other.
      expect(notes([booking(4, 4, 'Rex'), rows[2]], 4), isEmpty);
    });

    test('nor one that is blank, called off or already done', () {
      expect(
        notes([
          booking(1, 1, 'Biscuit', notes: '  '),
          booking(2, 1, 'Biscuit', notes: 'off', status: 'CANCELLED'),
          booking(3, 1, 'Biscuit', notes: 'missed', status: 'NO_SHOW'),
          booking(4, 1, 'Biscuit', notes: 'done', status: 'COMPLETED'),
        ], 1),
        isEmpty,
      );
    });
  });

  group('the timer', () {
    late List<Map<String, dynamic>> diary;
    late int diaryStatus;
    late List<Uri> diaryReads;

    Future<void> pumpTimer(WidgetTester tester, {int dogId = 1}) async {
      if (!getIt.isRegistered<DataService>()) {
        diaryReads = [];
        final api = ApiClient(
          baseUrl: 'http://test/api',
          httpClient: MockClient((request) async {
            const asJson = {'content-type': 'application/json'};
            if (request.url.path.endsWith('/appointments/')) {
              diaryReads.add(request.url);
              return http.Response(
                jsonEncode({'count': diary.length, 'next': null, 'results': diary}),
                diaryStatus,
                headers: asJson,
              );
            }
            return http.Response('{"count":0,"next":null,"results":[]}', 200,
                headers: asJson);
          }),
        );
        getIt.registerSingleton<ApiClient>(api);
        getIt.registerSingleton<DataService>(DataService(api));
        getIt.registerSingleton<GroomTimerService>(GroomTimerService());
        tester.view.physicalSize = const Size(800, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
      }
      await tester.pumpWidget(MaterialApp(
        key: UniqueKey(),
        theme: AppColors.lightTheme(),
        home: GroomTimerScreen(dogId: dogId, dogName: 'Biscuit'),
      ));
      await tester.pumpAndSettle();
    }

    setUp(() {
      // The screen waits for the timer's restore, which needs a keystore.
      FlutterSecureStorage.setMockInitialValues({});
      diaryStatus = 200;
      diary = [
        booking(1, 1, 'Biscuit', group: 7),
        booking(2, 2, 'Teddy', group: 7, notes: 'Check groin'),
      ];
    });

    testWidgets('pops the note up, names the dog, then keeps it on screen',
        (tester) async {
      await pumpTimer(tester);

      expect(find.text('Before you start'), findsOneWidget);
      final dialog = find.byType(AlertDialog);
      expect(find.descendant(of: dialog, matching: find.text('Teddy')), findsOneWidget);
      expect(find.descendant(of: dialog, matching: find.text('Check groin')), findsOneWidget);
      // Only today is asked for.
      final today = DateTime.now().toIso8601String().split('T').first;
      expect(diaryReads.first.queryParameters['from'], today);
      expect(diaryReads.first.queryParameters['to'], today);

      // A tap beside it is not an answer.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.text('Before you start'), findsOneWidget);

      await tester.tap(find.text('GOT IT'));
      await tester.pumpAndSettle();
      expect(find.text('Before you start'), findsNothing);
      expect(find.text('Check groin'), findsOneWidget);

      // And on the groom card, which is open when the dog is being checked.
      await tester.tap(find.text('FILL IN THE GROOM CARD'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Still on the clock'), findsOneWidget);
      expect(find.text('Check groin'), findsOneWidget);
    });

    testWidgets('comes up once a groom, and again if the note changes',
        (tester) async {
      await pumpTimer(tester);
      await tester.tap(find.text('GOT IT'));
      await tester.pumpAndSettle();

      await pumpTimer(tester);
      expect(find.text('Before you start'), findsNothing);
      expect(find.text('Check groin'), findsOneWidget);

      diary[1]['notes'] = 'Check groin, left side';
      await pumpTimer(tester);
      expect(find.text('Before you start'), findsOneWidget);
    });

    testWidgets('says nothing when nothing was written', (tester) async {
      diary = [booking(1, 1, 'Biscuit')];
      await pumpTimer(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.textContaining("Couldn't check"), findsNothing);
    });

    testWidgets('a diary it could not read is not "no notes"', (tester) async {
      diaryStatus = 500;
      await pumpTimer(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.textContaining("Couldn't check today's booking"), findsOneWidget);
    });

    testWidgets('a walk-in has no booking to ask about', (tester) async {
      await pumpTimer(tester, dogId: -12);
      expect(diaryReads, isEmpty);
      expect(find.byType(AlertDialog), findsNothing);
    });
  });

  test('having read it survives the app being killed', () {
    final session = GroomTimerSession(dogId: 1, dogName: 'Biscuit')
      ..notesSeen = '2:Check groin';
    final back = GroomTimerSession.fromJson(
      jsonDecode(jsonEncode(session.toJson())) as Map<String, dynamic>,
    );
    expect(back!.notesSeen, '2:Check groin');
  });

  group('the diary block', () {
    Future<void> pumpBlock(
      WidgetTester tester, {
      required List<Map<String, dynamic>> rows,
      required double width,
      bool compact = false,
    }) async {
      final placed = PlacedAppointment(
        appointment: Appointment.fromJson(rows.first),
        companions: rows.skip(1).map(Appointment.fromJson).toList(),
        column: 0,
        columnCount: 1,
        startMinutes: 30,
        durationMinutes: rows.first['duration_minutes'] as int,
      );
      await tester.pumpWidget(MaterialApp(
        theme: AppColors.lightTheme(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: AppointmentBlock(
                placed: placed,
                metrics: const TimelineMetrics(),
                compact: compact,
              ),
            ),
          ),
        ),
      ));
    }

    final icon = find.byIcon(Icons.sticky_note_2_outlined);

    testWidgets("marks a band when the note is on the second dog's booking",
        (tester) async {
      await pumpBlock(tester, width: 300, rows: [
        booking(1, 1, 'Biscuit', group: 7),
        booking(2, 2, 'Teddy', group: 7, notes: 'Check groin'),
      ]);
      expect(icon, findsOneWidget);
    });

    testWidgets('marks a nail trim and a week column too, without overflowing',
        (tester) async {
      await pumpBlock(tester,
          width: 300, rows: [booking(1, 1, 'Biscuit', notes: 'x', minutes: 20)]);
      expect(icon, findsOneWidget);
      await pumpBlock(tester,
          width: 49, compact: true, rows: [booking(1, 1, 'Biscuit', notes: 'x')]);
      expect(icon, findsOneWidget);
    });

    testWidgets('leaves a booking with nothing written alone', (tester) async {
      await pumpBlock(tester, width: 300, rows: [booking(1, 1, 'Biscuit')]);
      expect(icon, findsNothing);
    });
  });
}
