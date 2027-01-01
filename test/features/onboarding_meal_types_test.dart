// ignore_for_file: subtype_of_sealed_class

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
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

/// Afviser det næste batch, som den rigtige SDK gør: den lokale skrivning
/// rammer lytterne med det samme, fejlen kommer bagefter, og tilbagerulningen
/// til sidst.
class _Firestore extends Fake implements FirebaseFirestore {
  final inner = FakeFirebaseFirestore();
  bool rejectNextBatch = false;

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) => inner.collection(path);

  @override
  WriteBatch batch() {
    if (!rejectNextBatch) return inner.batch();
    rejectNextBatch = false;
    return _RejectedBatch(inner);
  }
}

class _RejectedBatch extends Fake implements WriteBatch {
  _RejectedBatch(this.firestore);
  final FakeFirebaseFirestore firestore;
  Map<String, dynamic>? userWrite;

  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) {
    if (document.path == 'users/u1') userWrite = data as Map<String, dynamic>;
  }

  @override
  Future<void> commit() async {
    final user = firestore.collection('users').doc('u1');
    final before = (await user.get()).data()!;
    await user.set(userWrite!, SetOptions(merge: true));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    Future<void>.delayed(const Duration(milliseconds: 50), () => user.set(before));
    throw FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
  }
}

MockFirebaseAuth _auth() => MockFirebaseAuth(
      signedIn: true,
      mockUser: MockUser(uid: 'u1', email: 'a@b.dk', displayName: 'Ann Olsen'),
    );

Future<void> _seed(_Firestore db, {bool onboarded = false}) async {
  await db.collection('households').doc('SK-1').set({
    'name': 'H',
    'members': ['u1'],
    'admin': 'u1',
  });
  await db.collection('users').doc('u1').set({
    'householdId': 'SK-1',
    'hasCompletedOnboarding': onboarded,
    'displayName': 'Ann Olsen',
  });
}

Future<List<Map<String, dynamic>>> _docs(_Firestore db, String path) async =>
    (await db.collection(path).get()).docs.map((d) => d.data()).toList();

/// Alle slots i madplanen, uanset uge og dag.
Future<Map<String, dynamic>> _slots(_Firestore db) async {
  final plans = await _docs(db, 'households/SK-1/meal_plans');
  if (plans.isEmpty) return {};
  return Map<String, dynamic>.from((plans.single['days'] as Map).values.single as Map);
}

void main() {
  late _Firestore db;
  late HouseholdNotifier notifier;
  // Alle værdier, state har haft undervejs.
  late List<bool> completed;

  Future<void> pump(WidgetTester tester, {double textScale = 1, bool seed = true}) async {
    db = _Firestore();
    if (seed) await _seed(db);
    notifier = HouseholdNotifier(firestore: db, auth: _auth());
    completed = [];
    notifier.addListener((s) => completed.add(s.hasCompletedOnboarding), fireImmediately: false);
    final router = GoRouter(initialLocation: '/onboarding', routes: [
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
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Finder nextButton() => find.byType(FilledButton);

  Future<void> next(WidgetTester tester) async {
    // Ved stor tekst kan bundlinjen skulle rulles.
    await tester.ensureVisible(nextButton());
    await tester.pumpAndSettle();
    await tester.tap(nextButton());
    await tester.pumpAndSettle();
  }

  Future<void> back(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Tilbage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tilbage'));
    await tester.pumpAndSettle();
  }

  Future<void> toggle(WidgetTester tester, String label) async {
    final tile = find.widgetWithText(SwitchListTile, label);
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();
  }

  bool isOn(WidgetTester tester, String label) =>
      tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, label)).value;

  /// Trin 1 → 4 med kun frokost og et eget måltid.
  Future<void> fillInLunch(WidgetTester tester) async {
    await next(tester);
    await toggle(tester, 'Frokost');
    await toggle(tester, 'Aftensmad');
    await next(tester);
    await next(tester);
    await tester.enterText(find.byType(TextFormField), 'Rugbrød');
  }

  test('firstMealFor: aftensmad hvis valgt, ellers første i rækkefølgen', () {
    expect(firstMealFor(MealType.values), MealType.dinner);
    expect(firstMealFor({MealType.snack, MealType.lunch}), MealType.lunch);
    expect(firstMealFor({MealType.snack, MealType.breakfast}), MealType.breakfast);
    expect(firstMealFor({MealType.snack}), MealType.snack);
  });

  testWidgets('trin 2: kun aftensmad er valgt, og mindst ét skal vælges', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(tester);
    await next(tester);

    expect(find.text('Hvilke måltider vil du planlægge?'), findsOneWidget);
    expect(find.text('Trin 2 af 4'), findsOneWidget);
    expect([for (final t in MealType.values) isOn(tester, t.label)], [false, false, true, false]);
    expect(
      tester.getSemantics(find.widgetWithText(SwitchListTile, 'Aftensmad')),
      containsSemantics(isSelected: true),
    );

    await toggle(tester, 'Aftensmad');
    expect(find.text('Vælg mindst ét måltid for at fortsætte.'), findsOneWidget);
    expect(tester.widget<FilledButton>(nextButton()).onPressed, isNull);

    await toggle(tester, 'Snack');
    expect(find.text('Vælg mindst ét måltid for at fortsætte.'), findsNothing);
    expect(tester.widget<FilledButton>(nextButton()).onPressed, isNotNull);
    semantics.dispose();
  });

  testWidgets('med aftensmad gemmes starter-opskriften, måltiderne og indkøb', (tester) async {
    await pump(tester);
    await next(tester);
    await toggle(tester, 'Frokost');
    await next(tester);
    await next(tester);
    expect(find.text('Hvad skal I have i aften?'), findsOneWidget);
    await next(tester);

    expect(find.text('Hjem'), findsOneWidget);
    expect(notifier.state.hasCompletedOnboarding, isTrue);
    expect(notifier.state.mealTypes, [MealType.lunch, MealType.dinner]);
    final user = (await db.collection('users').doc('u1').get()).data()!;
    expect(user['mealTypes'], ['lunch', 'dinner']);
    expect(user['hasCompletedOnboarding'], isTrue);
    final recipes = await _docs(db, 'recipes');
    expect(recipes.single['title'], starterRecipes.first.title);
    expect((await _slots(db)).keys, ['dinner']);
    expect(await _docs(db, 'households/SK-1/grocery_list'),
        hasLength(starterRecipes.first.ingredients.length));
  });

  testWidgets('fravalgt aftensmad: valgt starter-opskrift gemmes aldrig', (tester) async {
    await pump(tester);
    await next(tester);
    await next(tester);
    await next(tester);
    await tester.tap(find.text(starterRecipes[1].title));
    await tester.pumpAndSettle();

    await back(tester);
    await back(tester);
    await toggle(tester, 'Frokost');
    await toggle(tester, 'Aftensmad');
    await next(tester);
    await next(tester);

    expect(find.text('Frokost i dag'), findsOneWidget);
    expect(find.text(starterRecipes.first.title), findsNothing);
    expect(find.byType(TextFormField), findsOneWidget);
    await next(tester);
    expect(find.text('Indtast venligst et måltid, eller tryk på Spring over'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField), 'Rugbrød');
    await next(tester);

    expect(find.text('Hjem'), findsOneWidget);
    expect(await _docs(db, 'recipes'), isEmpty);
    final slots = await _slots(db);
    expect(slots.keys, ['lunch']);
    expect(slots['lunch']['directEntry'], 'Rugbrød');
    expect(notifier.state.mealTypes, [MealType.lunch]);
  });

  testWidgets('uden aftensmad giver tryk på hele kortet fokus til feltet', (tester) async {
    await pump(tester);
    await next(tester);
    await toggle(tester, 'Frokost');
    await toggle(tester, 'Aftensmad');
    await next(tester);
    await next(tester);

    await tester.tap(find.text('Skriv jeres eget måltid'));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus, isTrue);

    // Trykket må ikke fravælge starter-opskriften, hvis aftensmad vælges igen.
    await back(tester);
    await back(tester);
    await toggle(tester, 'Aftensmad');
    await next(tester);
    await next(tester);
    expect(find.byType(TextFormField), findsNothing);
  });

  testWidgets('spring over uden aftensmad gemmer valget men intet måltid', (tester) async {
    await pump(tester);
    await fillInLunch(tester);
    await tester.tap(find.text('Spring over'));
    await tester.pumpAndSettle();

    expect(find.text('Hjem'), findsOneWidget);
    expect((await db.collection('users').doc('u1').get()).data()!['mealTypes'], ['lunch']);
    expect(await _slots(db), isEmpty);
    expect(await _docs(db, 'households/SK-1/grocery_list'), isEmpty);
  });

  testWidgets('afvist batch: bliver på trin 4 med data, og nyt forsøg lykkes', (tester) async {
    await pump(tester);
    await fillInLunch(tester);
    db.rejectNextBatch = true;
    completed.clear();
    await next(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(completed, isNot(contains(true)));
    expect(find.text('Frokost i dag'), findsOneWidget);
    expect(find.textContaining('Kunne ikke gemme din opsætning'), findsOneWidget);
    expect(find.textContaining('Velkommen'), findsNothing);
    expect(find.text('Rugbrød'), findsOneWidget);
    expect(tester.widget<FilledButton>(nextButton()).onPressed, isNotNull);
    expect(notifier.state.mealTypes, MealType.values);

    await next(tester);
    expect(find.text('Hjem'), findsOneWidget);
    expect((await _slots(db)).keys, ['lunch']);
    expect(notifier.state.hasCompletedOnboarding, isTrue);
  });

  test('uden husstand: nyt forsøg genbruger den oprettede husstand', () async {
    final db = _Firestore();
    await db.collection('users').doc('u1').set({'hasCompletedOnboarding': false});
    final auth = _auth();
    final notifier = HouseholdNotifier(firestore: db, auth: auth);
    addTearDown(notifier.dispose);

    // Kaldes før lytterne har svaret, så der ikke findes nogen husstand.
    db.rejectNextBatch = true;
    Future<String?> complete() => notifier.completeOnboarding(
          householdName: 'Ny',
          adultsCount: 2,
          childrenCount: 0,
          preferences: const [],
          mealTypes: {MealType.snack},
          customMeal: 'Æble',
        );
    expect(await complete(), isNotNull);
    final id = notifier.state.householdId;
    expect(id, isNotNull);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(await complete(), isNull);
    await pumpEventQueue();

    expect(notifier.state.householdId, id);
    expect(await _docs(db, 'households'), hasLength(1));
  });

  test('tomt valg afvises uden at skrive', () async {
    final db = _Firestore();
    await _seed(db);
    final notifier = HouseholdNotifier(firestore: db, auth: _auth());
    addTearDown(notifier.dispose);
    await pumpEventQueue();

    final error = await notifier.completeOnboarding(
      householdName: 'H',
      adultsCount: 2,
      childrenCount: 0,
      preferences: const [],
      mealTypes: {},
    );

    expect(error, isNotNull);
    expect((await db.collection('users').doc('u1').get()).data()!['hasCompletedOnboarding'], isFalse);
  });

  test('eksisterende bruger uden mealTypes spørges ikke og ser alle fire', () async {
    final db = _Firestore();
    await _seed(db, onboarded: true);
    final notifier = HouseholdNotifier(firestore: db, auth: _auth());
    addTearDown(notifier.dispose);
    await pumpEventQueue();

    expect(notifier.state.hasCompletedOnboarding, isTrue);
    expect(notifier.state.mealTypes, MealType.values);
  });

  test('mealTypes bevares, når man accepterer en invitation', () async {
    final db = _Firestore();
    await _seed(db, onboarded: true);
    await db.collection('users').doc('u1').update({'mealTypes': ['lunch']});
    await db.collection('households').doc('SK-2').set({
      'name': 'Anden',
      'members': ['u2'],
      'admin': 'u2',
    });
    await db.collection('invitations').doc('i1').set(
        {'toUserEmail': 'a@b.dk', 'fromHouseholdId': 'SK-2', 'status': 'pending'});
    final notifier = HouseholdNotifier(firestore: db, auth: _auth());
    addTearDown(notifier.dispose);
    await pumpEventQueue();

    await notifier.acceptInvitation('i1');
    await pumpEventQueue();

    expect(notifier.state.householdId, 'SK-2');
    expect(notifier.state.mealTypes, [MealType.lunch]);
    expect((await db.collection('users').doc('u1').get()).data()!['mealTypes'], ['lunch']);
  });

  testWidgets('lille skærm med stor tekst: ingen overflow på trin 2-4', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pump(tester, textScale: 2);
    await next(tester);
    await toggle(tester, 'Aftensmad'); // viser forklaringen
    await toggle(tester, 'Aftensmad');
    await next(tester);
    await next(tester); // trin 4 med aftensmad
    await back(tester);
    await back(tester);
    await toggle(tester, 'Morgenmad');
    await toggle(tester, 'Aftensmad');
    await next(tester);
    await next(tester);
    expect(find.text('Morgenmad i dag'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), 'Grød');
    db.rejectNextBatch = true;
    await next(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.textContaining('Kunne ikke gemme'), findsOneWidget);
  });
}
