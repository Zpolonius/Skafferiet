import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skafferiet/core/providers/connectivity_provider.dart';
import 'package:skafferiet/core/services/connectivity_service.dart';
import 'package:skafferiet/core/services/meal_plan_dates.dart';
import 'package:skafferiet/core/theme/app_theme.dart';
import 'package:skafferiet/features/grocery/recurring/recurring_items_provider.dart';
import 'package:skafferiet/features/meal_plan/meal_plan_provider.dart';
import 'package:skafferiet/features/pantry/meal_deduction.dart';
import 'package:skafferiet/features/pantry/meal_deduction_card.dart';
import 'package:skafferiet/features/pantry/meal_deduction_runner.dart';
import 'package:skafferiet/features/profile/household_provider.dart';

class _Household extends StateNotifier<HouseholdState>
    with Mock
    implements HouseholdNotifier {
  _Household() : super(HouseholdState(householdId: 'h1'));
}

class _Connectivity implements ConnectivityService {
  bool connected = true;
  @override
  Future<bool> isConnected() async => connected;
  @override
  Stream<bool> get onConnectivityChanged => const Stream.empty();
}

class _CountingService extends MealDeductionService {
  int runs = 0;
  bool fail = false;
  _CountingService(FirebaseFirestore fs) : super(firestore: fs);

  @override
  Future<void> run(String householdId, DateTime today) {
    runs++;
    if (fail) return Future.error(Exception('offline'));
    return super.run(householdId, today);
  }
}

void main() {
  // Tirsdag; mandag 4/1 og søndag 3/1 ligger i hvert sit ugedokument.
  final today = DateTime(2027, 1, 5);
  late FakeFirebaseFirestore fs;
  late MealDeductionService service;

  CollectionReference<Map<String, dynamic>> col(String name) =>
      fs.collection('households').doc('h1').collection(name);

  setUp(() {
    fs = FakeFirebaseFirestore();
    service = MealDeductionService(firestore: fs, now: () => today);
  });

  Future<void> pantry(String id, String name, String quantity, String? unit) =>
      col('pantry_items').doc(id).set({
        'name': name,
        'quantity': quantity,
        'unit': unit,
        'category': 'Mejeri',
        'createdAt': 1,
        'updatedAt': 1,
      });

  Future<void> recipe(
          String id, String title, List<(String, num, String)> ingredients,
          {String? household = 'h1'}) =>
      fs.collection('recipes').doc(id).set({
        'title': title,
        'householdId': household,
        'ingredients': [
          for (final (name, quantity, unit) in ingredients)
            {
              'name': name,
              'quantity': quantity,
              'unit': unit,
              'category': 'Mejeri'
            },
        ],
      });

  Future<void> plan(DateTime day, String slot, String? recipeId,
      {String? directEntry}) {
    final at = locate(day);
    return col('meal_plans').doc(at.weekId).set({
      'days': {
        at.dayName: {
          slot: {'recipeId': recipeId, 'directEntry': directEntry}
        }
      }
    }, SetOptions(merge: true));
  }

  Future<void> through(DateTime day, {List<DeductedMeal> meals = const []}) =>
      col('pantry_state')
          .doc('meals')
          .set(MealDeductionLog(through: dateKey(day), meals: meals).toMap());

  Future<Map<String, String>> home() async => {
        for (final d in (await col('pantry_items').get()).docs)
          d['name'] as String: [d['quantity'], d['unit']].nonNulls.join(' '),
      };

  Future<MealDeductionLog?> log() async => MealDeductionLog.fromMap(
      (await col('pantry_state').doc('meals').get()).data());

  final yesterday = DateTime(2027, 1, 4);

  group('run', () {
    test('første gang trækkes gamle dage ikke fra', () async {
      await pantry('m', 'Mælk', '1', 'l');
      await recipe('r', 'Grød', [('Mælk', 5, 'dl')]);
      await plan(yesterday, 'dinner', 'r');
      await service.run('h1', today);
      expect(await home(), {'Mælk': '1 l'});
      expect((await log())!.through, '2027-01-04');
      expect((await log())!.meals, isEmpty);
      await service.run('h1', today);
      expect(await home(), {'Mælk': '1 l'});
    });

    test('kun dage før i dag, og kun én gang', () async {
      await pantry('m', 'Mælk', '2', 'l');
      await recipe('r', 'Grød', [('Mælk', 5, 'dl')]);
      await through(DateTime(2027, 1, 3));
      await plan(DateTime(2027, 1, 3), 'dinner', 'r');
      await plan(yesterday, 'dinner', 'r');
      await plan(today, 'dinner', 'r');
      await plan(DateTime(2027, 1, 6), 'dinner', 'r');
      await service.run('h1', today);
      expect(await home(), {'Mælk': '1,5 l'});
      await service.run('h1', today);
      expect(await home(), {'Mælk': '1,5 l'});
      expect((await log())!.meals.single.key, '2027-01-04/dinner');
    });

    test('flere dage hen over et ugeskift, i rækkefølge', () async {
      await pantry('m', 'Mælk', '8', 'dl');
      await recipe('a', 'Grød', [('Mælk', 5, 'dl')]);
      await recipe('b', 'Kakao', [('Mælk', 5, 'dl')], household: null);
      await through(DateTime(2027, 1, 2));
      await plan(yesterday, 'snack', 'b');
      await plan(DateTime(2027, 1, 3), 'breakfast', 'a');
      await service.run('h1', today);
      expect(await home(), isEmpty);
      final meals = (await log())!.meals;
      expect([for (final m in meals) '${m.title}: ${m.takes.single.label}'],
          ['Grød: Mælk 5 dl', 'Kakao: Mælk 3 dl']);
    });

    test('højst 14 dage hentes ind', () async {
      await pantry('m', 'Mælk', '9', 'l');
      await recipe('r', 'Grød', [('Mælk', 1, 'l')]);
      await through(DateTime(2026, 11, 1));
      await plan(DateTime(2026, 12, 21), 'dinner', 'r');
      await plan(DateTime(2026, 12, 22), 'dinner', 'r');
      await service.run('h1', today);
      expect(await home(), {'Mælk': '8 l'});
    });

    test('fritekst, slettet opskrift og tomt Køleskab ændrer intet', () async {
      await through(DateTime(2027, 1, 3));
      await plan(yesterday, 'lunch', null, directEntry: 'Mælk');
      await plan(yesterday, 'dinner', 'slettet');
      await service.run('h1', today);
      expect((await log())!.through, '2027-01-04');

      await pantry('m', 'Mælk', '9', 'l');
      await recipe('r', 'Andet', [('Smør', 1, 'g')]);
      await through(DateTime(2027, 1, 3));
      await service.run('h1', today);
      expect(await home(), {'Mælk': '9 l'});
      expect((await log())!.meals, isEmpty);
    });

    test('andre varer og deres felter røres ikke', () async {
      await pantry('m', 'Mælk', '1', 'l');
      await pantry('s', 'Smør', '250', 'g');
      await recipe('r', 'Grød', [('Mælk', 2, 'dl')]);
      await through(DateTime(2027, 1, 3));
      await plan(yesterday, 'dinner', 'r');
      await service.run('h1', today);
      final milk = (await col('pantry_items').doc('m').get()).data()!;
      expect(milk, {
        'name': 'Mælk',
        'quantity': '8',
        'unit': 'dl',
        'category': 'Mejeri',
        'createdAt': 1,
        'updatedAt': today.millisecondsSinceEpoch,
      });
      expect((await col('pantry_items').doc('s').get())['updatedAt'], 1);
    });

    test('retter ældre end 14 dage forsvinder fra listen', () async {
      DeductedMeal meal(String date) => DeductedMeal(
          date: date, slot: 'dinner', title: 'x', takes: [], skipped: ['y']);
      await through(DateTime(2027, 1, 3),
          meals: [meal('2026-12-21'), meal('2026-12-22')]);
      await service.run('h1', today);
      expect([for (final m in (await log())!.meals) m.date], ['2026-12-22']);
    });
  });

  group('undo og dismiss', () {
    Future<List<DeductedMeal>> deducted() async {
      await pantry('m', 'Mælk', '1', 'l');
      await pantry('s', 'Smør', '50', 'g');
      await recipe('a', 'Grød', [('Mælk', 2, 'dl'), ('Smør', 50, 'g')]);
      await recipe('b', 'Kakao', [('Mælk', 3, 'dl')]);
      await through(DateTime(2027, 1, 3));
      await plan(yesterday, 'breakfast', 'a');
      await plan(yesterday, 'snack', 'b');
      await service.run('h1', today);
      expect(await home(), {'Mælk': '5 dl'});
      return (await log())!.meals;
    }

    test('kun den fortrudte ret lægges tilbage, og kun én gang', () async {
      final meals = await deducted();
      await service.undo('h1', meals.first);
      await service.undo('h1', meals.first);
      expect(await home(), {'Mælk': '7 dl', 'Smør': '50 g'});
      await service.undo('h1', meals.last);
      expect(await home(), {'Mælk': '1 l', 'Smør': '50 g'});
      expect((await log())!.meals, isEmpty);
      await service.run('h1', today);
      expect(await home(), {'Mælk': '1 l', 'Smør': '50 g'});
    });

    test('ændringer imens bevares', () async {
      final meals = await deducted();
      await pantry('m', 'Mælk', '3', 'l');
      await pantry('s', 'Ost', '1', 'stk');
      await service.undo('h1', meals.first);
      expect(await home(), {'Mælk': '3,2 l', 'Ost': '1 stk', 'Smør': '50 g'});
    });

    test('Luk fjerner kun de viste retter', () async {
      final meals = await deducted();
      await service.dismiss('h1', [meals.first]);
      expect((await log())!.meals.single.title, 'Kakao');
      expect((await log())!.through, '2027-01-04');
      expect(await home(), {'Mælk': '5 dl'});
    });
  });

  group('widgets', () {
    late _Connectivity connectivity;
    late DateTime clock;

    Future<void> pump(WidgetTester tester, {MealDeductionService? use}) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      connectivity = _Connectivity();
      clock = today;
      await tester.pumpWidget(ProviderScope(
        overrides: [
          householdProvider.overrideWith((ref) => _Household()),
          clockProvider.overrideWithValue(() => clock),
          connectivityServiceProvider.overrideWithValue(connectivity),
          mealDeductionServiceProvider.overrideWithValue(use ?? service),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(
            body: MealDeductionRunner(
              child: SingleChildScrollView(child: MealDeductionCard()),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> seed() async {
      await pantry('m', 'Mælk', '1', 'l');
      await pantry('h', 'Hvidløg', '1', 'stk');
      await recipe('r', 'Lasagne', [('Mælk', 2, 'dl'), ('Hvidløg', 2, 'fed')]);
      await through(DateTime(2027, 1, 3));
      await plan(yesterday, 'dinner', 'r');
    }

    testWidgets('åbning trækker fra og viser det, og Fortryd virker',
        (tester) async {
      await seed();
      await pump(tester);
      expect(find.text('Lasagne · i går'), findsOneWidget);
      expect(find.text('Mælk 2 dl'), findsOneWidget);
      expect(find.textContaining('kan ikke omregnes: Hvidløg'), findsOneWidget);
      expect(await home(), {'Mælk': '8 dl', 'Hvidløg': '1 stk'});

      await tester.tap(find.text('Fortryd'));
      await tester.pumpAndSettle();
      expect(await home(), {'Mælk': '1 l', 'Hvidløg': '1 stk'});
      expect(find.text('Trukket fra Køleskabet'), findsNothing);
      expect(
          find.text('Lasagne er lagt tilbage i Køleskabet.'), findsOneWidget);
    });

    testWidgets('offline: besked, og intet ændres', (tester) async {
      await seed();
      await pump(tester);
      connectivity.connected = false;
      await tester.tap(find.text('Fortryd'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Du er offline'), findsOneWidget);
      expect(await home(), {'Mælk': '8 dl', 'Hvidløg': '1 stk'});
    });

    testWidgets('Luk skjuler kortet', (tester) async {
      await seed();
      await pump(tester);
      await tester.tap(find.text('Luk'));
      await tester.pumpAndSettle();
      expect(find.text('Trukket fra Køleskabet'), findsNothing);
      expect(await home(), {'Mælk': '8 dl', 'Hvidløg': '1 stk'});
    });

    testWidgets('mange retter foldes ind, nyeste først', (tester) async {
      await through(yesterday, meals: [
        for (var d = 1; d <= 4; d++)
          DeductedMeal(
              date: '2027-01-0$d',
              slot: 'dinner',
              title: 'Ret $d',
              takes: const [],
              skipped: const ['x']),
      ]);
      await pump(tester);
      expect(find.text('Ret 4 · i går'), findsOneWidget);
      expect(find.text('Ret 3 · søndag 3/1'), findsOneWidget);
      expect(find.textContaining('Ret 1'), findsNothing);
      await tester.tap(find.text('Vis 1 mere'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Ret 1'), findsOneWidget);
    });

    testWidgets('Luk fjerner ikke retter, man ikke har set', (tester) async {
      await through(yesterday, meals: [
        for (var d = 1; d <= 4; d++)
          DeductedMeal(
              date: '2027-01-0$d',
              slot: 'dinner',
              title: 'Ret $d',
              takes: const [],
              skipped: const ['x']),
      ]);
      await pump(tester);
      await tester.tap(find.text('Luk'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Ret 1'), findsOneWidget);
      expect(find.textContaining('Ret 4'), findsNothing);
    });

    testWidgets('et fejlet forsøg prøves igen, når appen åbnes igen',
        (tester) async {
      await seed();
      final counting = _CountingService(fs)..fail = true;
      await pump(tester, use: counting);
      expect(counting.runs, 1);
      expect((await home())['Mælk'], '1 l');
      counting.fail = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect((await home())['Mælk'], '8 dl');
      expect(counting.runs, 2);
    });

    testWidgets('dagen skifter, mens appen er åben', (tester) async {
      await seed();
      await plan(today, 'dinner', 'r');
      await pump(tester);
      expect((await home())['Mælk'], '8 dl');
      clock = DateTime(2027, 1, 6);
      ProviderScope.containerOf(tester.element(find.byType(MealDeductionCard)))
          .read(todayProvider.notifier)
          .refresh();
      await tester.pumpAndSettle();
      expect((await home())['Mælk'], '6 dl');
      expect(find.text('Lasagne · mandag 4/1'), findsOneWidget);
    });

    testWidgets('loggen oprettes ikke igen, når husstanden slettes',
        (tester) async {
      await through(yesterday);
      await pump(tester);
      await col('pantry_state').doc('meals').delete();
      await tester.pumpAndSettle();
      expect((await col('pantry_state').get()).docs, isEmpty);
    });
  });
}
