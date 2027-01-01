// ignore_for_file: subtype_of_sealed_class

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skafferiet/core/models/meal_type.dart';
import 'package:skafferiet/features/auth/auth_provider.dart';
import 'package:skafferiet/features/onboarding/onboarding_screen.dart';
import 'package:skafferiet/features/onboarding/starter_recipes.dart';
import 'package:skafferiet/features/profile/household_provider.dart';

class _MockAuthNotifier extends StateNotifier<AuthState> with Mock implements AuthNotifier {
  _MockAuthNotifier() : super(AuthState());
}

/// Batchen venter på [gate], som et langsomt net.
class _SlowFirestore extends Fake implements FirebaseFirestore {
  final inner = FakeFirebaseFirestore();
  Completer<void>? gate;
  @override
  CollectionReference<Map<String, dynamic>> collection(String path) => inner.collection(path);
  @override
  WriteBatch batch() => gate == null ? inner.batch() : _SlowBatch(inner.batch(), gate!);
}

class _SlowBatch extends Fake implements WriteBatch {
  _SlowBatch(this.inner, this.gate);
  final WriteBatch inner;
  final Completer<void> gate;
  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) =>
      inner.set(document, data, options);
  @override
  Future<void> commit() async {
    await gate.future;
    await inner.commit();
  }
}

class _SwitchableAuth extends Fake implements FirebaseAuth {
  final _users = StreamController<User?>.broadcast();
  @override
  User? currentUser;
  @override
  Stream<User?> authStateChanges() => _users.stream;
  void signIn(User? user) {
    currentUser = user;
    _users.add(user);
  }
}

final _userA = MockUser(uid: 'u1', email: 'a@b.dk', displayName: 'Ann Olsen');
final _userB = MockUser(uid: 'u2', email: 'b@b.dk', displayName: 'Bo Hansen');

Future<void> _seed(FirebaseFirestore db) async {
  await db.collection('households').doc('SK-1').set({
    'name': 'H',
    'members': ['u1'],
    'admin': 'u1',
  });
  await db.collection('users').doc('u1').set({
    'householdId': 'SK-1',
    'hasCompletedOnboarding': false,
    'displayName': 'Ann Olsen',
  });
}

void main() {
  for (final fails in [false, true]) {
    test('brugerskift midt i skrivningen (fejler: $fails): B får sin egen husstand', () async {
      final db = _SlowFirestore();
      await _seed(db);
      await db.collection('households').doc('SK-2').set({
        'name': 'B',
        'members': ['u2'],
        'admin': 'u2',
      });
      await db.collection('users').doc('u2').set({
        'householdId': 'SK-2',
        'hasCompletedOnboarding': true,
        'displayName': 'Bo Hansen',
      });
      final auth = _SwitchableAuth();
      final notifier = HouseholdNotifier(firestore: db, auth: auth);
      addTearDown(notifier.dispose);
      auth.signIn(_userA);
      await pumpEventQueue();
      expect(notifier.state.householdId, 'SK-1');

      final gate = db.gate = Completer<void>();
      final saving = notifier.completeOnboarding(
        householdName: 'A',
        adultsCount: 1,
        childrenCount: 0,
        preferences: const [],
        mealTypes: {MealType.lunch},
      );
      await pumpEventQueue();
      auth.signIn(null);
      await pumpEventQueue();
      auth.signIn(_userB);
      await pumpEventQueue();
      final during = notifier.state;
      fails ? gate.completeError(Exception('nej')) : gate.complete();
      await saving;
      await pumpEventQueue();
      final after = notifier.state;
      expect(during.householdId, 'SK-2');
      expect(after.householdId, 'SK-2');
      expect(after.mealTypes, MealType.values);
    });
  }

  test('uden aftensmad gemmes en starter-opskrift aldrig', () async {
    final db = _SlowFirestore();
    await _seed(db);
    final auth = MockFirebaseAuth(signedIn: true, mockUser: _userA);
    final notifier = HouseholdNotifier(firestore: db, auth: auth);
    addTearDown(notifier.dispose);
    await pumpEventQueue();
    final error = await notifier.completeOnboarding(
      householdName: 'A',
      adultsCount: 1,
      childrenCount: 0,
      preferences: const [],
      mealTypes: {MealType.lunch},
      starterRecipe: starterRecipes.first,
    );
    expect(error, isNull);
    expect((await db.collection('recipes').get()).docs, isEmpty);
  });

  Future<HouseholdNotifier> pump(WidgetTester tester,
      {double scale = 1, _SlowFirestore? firestore, List<String>? log}) async {
    final db = firestore ?? _SlowFirestore();
    await _seed(db);
    final notifier =
        HouseholdNotifier(firestore: db, auth: MockFirebaseAuth(signedIn: true, mockUser: _userA));
    final refresh = ValueNotifier(0);
    notifier.addListener((s) {
      log?.add('${s.hasCompletedOnboarding}:${s.mealTypes.map((t) => t.key).join(',')}');
      refresh.value++;
    }, fireImmediately: false);
    // Samme redirect som main.dart.
    final router = GoRouter(
        initialLocation: '/onboarding',
        refreshListenable: refresh,
        redirect: (_, s) {
          final h = notifier.state;
          final on = s.matchedLocation == '/onboarding';
          if (!h.hasCompletedOnboarding && !h.isLoading && !on) return '/onboarding';
          if (h.hasCompletedOnboarding && on) return '/';
          return null;
        },
        routes: [
          GoRoute(path: '/onboarding', builder: (_, __) => const OnboardingScreen()),
          GoRoute(path: '/', builder: (_, __) => const Scaffold(body: Text('Hjem'))),
        ]);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        authProvider.overrideWith((ref) => _MockAuthNotifier()),
        householdProvider.overrideWith((ref) => notifier),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    return notifier;
  }

  Future<void> next(WidgetTester tester) async {
    await tester.ensureVisible(find.byType(FilledButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
  }

  Future<void> toggle(WidgetTester tester, String label) async {
    await tester.ensureVisible(find.widgetWithText(SwitchListTile, label));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SwitchListTile, label));
    await tester.pumpAndSettle();
  }

  testWidgets('routeren: skærmen bliver, mens der gemmes, og måltiderne er rigtige fra start',
      (tester) async {
    final db = _SlowFirestore();
    final log = <String>[];
    await pump(tester, firestore: db, log: log);
    await next(tester);
    await toggle(tester, 'Frokost');
    await toggle(tester, 'Aftensmad');
    await next(tester);
    await next(tester);
    await tester.enterText(find.byType(TextFormField), 'Suppe');
    final gate = db.gate = Completer<void>();
    log.clear();
    await tester.tap(find.byType(FilledButton));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Frokost i dag'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Hjem'), findsOneWidget);
    expect(find.textContaining('Velkommen'), findsOneWidget);
    expect(log.where((l) => l.startsWith('true')).toSet(), {'true:lunch'});
  });

  testWidgets('måltidskortene opfylder retningslinjerne for tilgængelighed', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(tester);
    await next(tester);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await toggle(tester, 'Aftensmad');
    expect(tester.getSemantics(find.text('Vælg mindst ét måltid for at fortsætte.')),
        containsSemantics(isLiveRegion: true));
    semantics.dispose();
  });

  for (final (w, h, kb) in [(320.0, 568.0, 253.0), (360.0, 640.0, 280.0)]) {
    for (final scale in [1.5, 2.0]) {
      testWidgets('åbent tastatur ${w.toInt()}x${h.toInt()} skala $scale: trin 4', (tester) async {
        tester.view.physicalSize = Size(w, h);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await pump(tester, scale: scale);
        await next(tester);
        await toggle(tester, 'Frokost');
        await toggle(tester, 'Aftensmad');
        await next(tester);
        await next(tester);
        await tester.ensureVisible(find.byType(TextFormField));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(TextFormField));
        tester.view.viewInsets = FakeViewPadding(bottom: kb);
        await tester.pumpAndSettle();
        final page = tester.getSize(find.byType(PageView));
        expect(tester.takeException(), isNull);
        expect(page.height, greaterThan(40));
        // Knapperne er der igen, når tastaturet lukkes.
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pumpAndSettle();
        expect(find.byType(FilledButton), findsOneWidget);
      });
    }
  }
}
