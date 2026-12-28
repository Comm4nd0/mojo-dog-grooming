/// The December 2026 review: saved grooms that could not upload, opening the
/// app on a bad day, the lock, and search.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mojo_app/main.dart';
import 'package:mojo_app/models/models.dart';
import 'package:mojo_app/screens/lock_screen.dart';
import 'package:mojo_app/screens/staff/pending_grooms_screen.dart';
import 'package:mojo_app/services/api_client.dart';
import 'package:mojo_app/services/auth_service.dart';
import 'package:mojo_app/services/biometric_service.dart';
import 'package:mojo_app/services/data_service.dart';
import 'package:mojo_app/services/offline_store.dart';
import 'package:mojo_app/services/service_locator.dart';

class _Finger implements BiometricAuthenticator {
  bool passes = true;
  @override
  Future<BiometricCapability> capability() async =>
      const BiometricCapability(available: true, label: 'Fingerprint');
  @override
  Future<bool> authenticate(String reason) async => passes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  late Map<String, String> disk;

  setUp(() {
    disk = {};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      switch (call.method) {
        case 'read':
          return disk[args['key']];
        case 'write':
          disk[args['key'] as String] = args['value'] as String;
        case 'delete':
          disk.remove(args['key']);
      }
      return null;
    });
  });

  http.Response json(Object value, [int status = 200]) =>
      http.Response(jsonEncode(value), status, headers: {'content-type': 'application/json'});
  ApiClient api(Future<http.Response> Function(http.Request) handler) =>
      ApiClient(baseUrl: 'https://test/api', httpClient: MockClient(handler));
  Map<String, dynamic> groom(String reference, int dog) => {
        'client_reference': reference, 'dog': dog, 'started_at': '2026-12-01T09:00:00Z', 'timings': <dynamic>[],
      };

  group('Saved grooms', () {
    late OfflineStore store;
    late List<int> posted;

    setUp(() async {
      store = OfflineStore();
      await store.activate('staff-7');
      posted = [];
    });

    DataService service({
      required http.Response Function(int dog) onPost,
      http.Response Function()? onBook,
    }) =>
        DataService(
          api((request) async {
            if (request.url.path.endsWith('/auth/users/me/')) return json({'is_staff': true});
            if (request.method == 'POST') {
              final dog = (jsonDecode(request.body) as Map)['dog'] as int;
              posted.add(dog);
              return onPost(dog);
            }
            return onBook?.call() ?? json({'saved_at': '2026-12-01T12:00:00Z'});
          }),
          offline: store,
        );

    test('one the server falls over on does not hold up the rest', () async {
      await store.enqueue(groom('a', 1), 'Rolo');
      await store.enqueue(groom('b', 2), 'Tank');
      final data = service(onPost: (dog) => dog == 1 ? json({}, 500) : json({'id': 9}));
      await data.syncOffline();
      expect(posted, [1, 2]);
      expect(store.pending.single['dog_name'], 'Rolo');
      expect(store.isOffline, isFalse);
      // Nothing is known to be wrong with it, so it goes again next time.
      await data.syncOffline();
      expect(posted, [1, 2, 1]);
    });

    test('one that times out does not hold up the rest, or mark the app offline', () async {
      await store.enqueue(groom('a', 1), 'Rolo');
      await store.enqueue(groom('b', 2), 'Tank');
      final data = service(
        onPost: (dog) => dog == 1 ? throw const SocketException('slow') : json({'id': 9}),
      );
      await data.syncOffline();
      expect(store.pending.single['dog_name'], 'Rolo');
      expect(store.isOffline, isFalse);
    });

    test('one refused is not sent again until somebody asks', () async {
      await store.enqueue(groom('a', 1), 'Rolo');
      final data = service(onPost: (_) => json({'dog': ['Gone.']}, 400));
      await data.syncOffline();
      await data.syncOffline();
      expect(posted, [1]);
      await data.syncOffline(retryRejected: true);
      expect(posted, [1, 1]);
    });

    test('back online once the server answers, even if the offline copy fails', () async {
      for (final book in <http.Response Function()>[
        () => json({}, 500),
        () => throw const SocketException('slow'),
      ]) {
        store.status(offline: true);
        await service(onPost: (_) => json({'id': 1}), onBook: book).syncOffline();
        expect(store.isOffline, isFalse);
        expect(store.syncing, isFalse);
      }
    });

    testWidgets('one that will never upload can be deleted, after being asked', (tester) async {
      await tester.runAsync(() async {
        await store.enqueue(groom('a', 1), 'Rolo');
        await store.reject('a', 'This dog no longer exists.');
      });
      getIt.registerSingleton<DataService>(service(onPost: (_) => json({'id': 1})));
      addTearDown(getIt.reset);
      await tester.pumpWidget(const MaterialApp(home: PendingGroomsScreen()));
      await tester.tap(find.text('DELETE'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('KEEP IT'));
      await tester.pumpAndSettle();
      expect(store.pendingCount, 1);
      await tester.tap(find.text('DELETE'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'DELETE').last);
      await tester.pumpAndSettle();
      expect(store.pendingCount, 0);
    });
  });

  void remember({bool staff = true, bool biometrics = false, int? clientId}) {
    disk['mojo_accounts'] = jsonEncode({
      'active': 'sam',
      'accounts': [
        {'username': 'sam', 'user_id': 7, 'token': 't', 'is_staff': staff,
         'biometrics': biometrics, 'client_id': clientId},
      ],
    });
  }

  group('Opening the app', () {
    test('a server error is not a reason to ask for a password', () async {
      remember();
      final auth = AuthService(api((_) async => json({}, 502)));
      await auth.restore();
      expect(auth.isSignedIn, isTrue);
      expect(auth.isStaff, isTrue);
    });

    test('a refused token still is', () async {
      remember();
      final auth = AuthService(api((_) async => json({'detail': 'Invalid token.'}, 401)));
      await auth.restore();
      expect(auth.isSignedIn, isFalse);
    });

    test('a client with no signal is not asked to claim their profile', () async {
      for (final id in [4, null]) {
        remember(staff: false, clientId: id);
        final auth = AuthService(api((_) async => throw const SocketException('offline')));
        await auth.restore();
        expect(auth.user!.clientId, id);
        expect(auth.user!.needsToClaimProfile, isFalse);
      }
    });
  });

  group('The lock', () {
    late DateTime clock;
    late _Finger finger;
    late AuthService auth;

    Future<void> open({bool biometrics = true}) async {
      clock = DateTime(2026, 12, 1, 9);
      finger = _Finger();
      remember(staff: false, biometrics: biometrics, clientId: 4);
      auth = AuthService(
        api((_) async => json({'id': 7, 'username': 'sam', 'is_staff': false, 'client_id': 4,
          'count': 0, 'next': null, 'results': <dynamic>[]})),
        biometrics: finger, now: () => clock,
      );
    }

    void away(Duration time) {
      auth.appHidden();
      clock = clock.add(time);
      auth.appResumed();
    }

    test('comes back after five minutes away, not after the camera', () async {
      await open();
      await auth.restore();
      await auth.unlock();
      away(const Duration(minutes: 2));
      expect(auth.isLocked, isFalse);
      away(const Duration(minutes: 6));
      expect(auth.isLocked, isTrue);
      expect(auth.lockCoversSession, isTrue);
      finger.passes = false;
      expect(await auth.unlock(), isFalse);
      expect(auth.isLocked, isTrue);
      finger.passes = true;
      expect(await auth.unlock(), isTrue);
      expect(auth.isLocked, isFalse);
    });

    test('never for an account that did not ask for it', () async {
      await open(biometrics: false);
      await auth.restore();
      away(const Duration(hours: 6));
      expect(auth.isLocked, isFalse);
    });

    testWidgets('covers a half-typed form and gives it back', (tester) async {
      await open();
      getIt.registerSingleton<AuthService>(auth);
      getIt.registerSingleton<DataService>(DataService(api((_) async => json({'count': 0, 'next': null, 'results': <dynamic>[]}))));
      addTearDown(getIt.reset);
      await tester.pumpWidget(const MojoApp());
      await tester.pumpAndSettle();
      expect(auth.isLocked, isFalse, reason: 'the first lock was passed');

      final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
      navigator.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: TextField(key: Key('form'))),
      ));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('form')), 'half a groom card');

      finger.passes = false;
      away(const Duration(minutes: 10));
      await tester.pumpAndSettle();
      expect(find.byType(LockScreen), findsOneWidget);
      expect(find.text('half a groom card').hitTestable(), findsNothing);

      finger.passes = true;
      await tester.tap(find.text('UNLOCK'));
      await tester.pumpAndSettle();
      expect(find.byType(LockScreen), findsNothing);
      expect(find.text('half a groom card').hitTestable(), findsOneWidget);

      finger.passes = false;
      away(const Duration(minutes: 10));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use a password instead'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('form')), findsNothing, reason: 'not left over the login form');
    });
  });

  test('search takes a full name, and a number however it was spaced', () {
    const fields = ['Bunny', 'Alice Smith', 'MOJO-001'];
    for (final text in ['Alice Smith', 'smith alice', 'bunny smith', '07700900001', '+44 7700 900001', '900001', '']) {
      expect(matchesPerson(text, fields, phone: '07700 900001'), isTrue, reason: text);
    }
    for (final text in ['Alice Brown', '07700900002']) {
      expect(matchesPerson(text, fields, phone: '07700 900001'), isFalse, reason: text);
    }
    expect(matchesPerson('07700900001', fields, phone: '+44 (7700) 900-001'), isTrue);
  });
}
