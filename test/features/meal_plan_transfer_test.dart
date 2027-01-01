// #76: "Overfør til indkøb" lægger ens varer sammen, både i ugen og med
// ukrydsede linjer på listen.

// ignore_for_file: subtype_of_sealed_class

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skafferiet/core/models/meal_type.dart';
import 'package:skafferiet/core/models/recipe.dart';
import 'package:skafferiet/core/theme/app_theme.dart';
import 'package:skafferiet/features/auth/auth_provider.dart';
import 'package:skafferiet/features/grocery/grocery_provider.dart';
import 'package:skafferiet/features/grocery/recurring/recurring_items_provider.dart';
import 'package:skafferiet/features/meal_plan/meal_plan_provider.dart';
import 'package:skafferiet/features/meal_plan/meal_plan_screen.dart';
import 'package:skafferiet/features/profile/household_provider.dart';
import 'package:skafferiet/features/recipes/recipes_provider.dart';

class _User extends Mock implements User {}

class _Auth extends StateNotifier<AuthState> with Mock implements AuthNotifier {
  _Auth(super.state);
}

class _Household extends StateNotifier<HouseholdState>
    implements HouseholdNotifier {
  _Household(List<MealType> types)
      : super(HouseholdState(householdId: 'h1', mealTypes: types));

  void move(String id) => state = HouseholdState(householdId: id);

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Recipes extends StreamNotifier<List<Recipe>> implements RecipesNotifier {
  _Recipes(this.recipes);

  /// `null` = opskrifterne hentes stadig.
  final List<Recipe>? recipes;
  @override
  Stream<List<Recipe>> build() =>
      recipes == null ? const Stream.empty() : Stream.value(recipes!);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

typedef _Map = Map<String, dynamic>;

/// Fake hvor batchen og læsningen af indkøbslisten kan styres.
class _Firestore extends FakeFirebaseFirestore {
  int commits = 0;

  /// Alt der er lagt i en batch med `set`.
  final written = <_Map>[];

  /// Får den næste `commit` i stedet for den almindelige.
  Future<void> Function()? onCommit;

  /// Kaster, før noget er sendt.
  bool failBatch = false;

  /// Køres i stedet for at læse listen på serveren.
  Future<void> Function()? onServerRead;
  bool failCacheRead = false;

  @override
  WriteBatch batch() {
    if (failBatch) {
      failBatch = false;
      throw StateError('batch');
    }
    return _Batch(this, super.batch());
  }

  @override
  CollectionReference<_Map> collection(String path) {
    final inner = super.collection(path);
    return path == 'households' ? _Households(this, inner) : inner;
  }
}

class _Households extends Mock implements CollectionReference<_Map> {
  _Households(this.fs, this.inner);
  final _Firestore fs;
  final CollectionReference<_Map> inner;

  @override
  DocumentReference<_Map> doc([String? path]) =>
      _HouseholdDoc(fs, inner.doc(path));
}

class _HouseholdDoc extends Mock implements DocumentReference<_Map> {
  _HouseholdDoc(this.fs, this.inner);
  final _Firestore fs;
  final DocumentReference<_Map> inner;

  @override
  CollectionReference<_Map> collection(String path) {
    final c = inner.collection(path);
    return path == 'grocery_list' ? _GroceryList(fs, c) : c;
  }
}

class _GroceryList extends Mock implements CollectionReference<_Map> {
  _GroceryList(this.fs, this.inner);
  final _Firestore fs;
  final CollectionReference<_Map> inner;

  @override
  DocumentReference<_Map> doc([String? path]) => inner.doc(path);

  @override
  Stream<QuerySnapshot<_Map>> snapshots(
          {bool includeMetadataChanges = false,
          ListenSource source = ListenSource.defaultSource}) =>
      inner.snapshots();

  @override
  Future<QuerySnapshot<_Map>> get([GetOptions? options]) async {
    if (options?.source == Source.cache) {
      if (fs.failCacheRead) throw StateError('cache');
    } else {
      await fs.onServerRead?.call();
    }
    return inner.get();
  }
}

class _Batch implements WriteBatch {
  _Batch(this.fs, this.inner);
  final _Firestore fs;
  final WriteBatch inner;

  @override
  Future<void> commit() {
    fs.commits++;
    final hook = fs.onCommit;
    fs.onCommit = null;
    return hook == null ? inner.commit() : hook();
  }

  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) {
    fs.written.add(data as _Map);
    inner.set(document, data, options);
  }

  @override
  void update<T>(DocumentReference<T> document, T data) =>
      inner.update(document, data);

  @override
  void delete(DocumentReference document) => inner.delete(document);
}

Ingredient _ing(String name,
        {double quantity = 200, String unit = 'g', String category = 'Kød'}) =>
    Ingredient(name: name, quantity: quantity, unit: unit, category: category);

Recipe _recipe(String id, [List<Ingredient>? ingredients]) => Recipe(
      id: id,
      title: id,
      category: RecipeCategory.aftensmad,
      calories: 1,
      time: '1 min',
      ingredients: ingredients ?? [_ing('Hakket oksekød')],
    );

const _plan = '2026-10-12';

void main() {
  late _Firestore fs;
  late _Household household;
  late DateTime now;
  late List<Recipe> recipes;

  CollectionReference<_Map> col(String name, [String id = 'h1']) =>
      fs.collection('households').doc(id).collection(name);

  Future<List<_Map>> lines([String id = 'h1']) async =>
      [for (final d in (await col('grocery_list', id).get()).docs) d.data()];

  Future<void> seedPlan(Map<String, dynamic> days) =>
      col('meal_plans').doc(_plan).set({'days': days});

  Map<String, dynamic> slot(String id) => {'recipeId': id};

  /// Acceptancens uge: to retter på hver sin dag.
  Future<void> seedTwoDishes() => seedPlan({
        'Mandag': {'dinner': slot('a')},
        'Tirsdag': {'lunch': slot('b')},
      });

  Future<void> seedLine(String id,
          {String name = 'Hakket oksekød',
          String quantity = '100',
          String? unit = 'g',
          bool isChecked = false,
          String source = 'manual',
          String? recurringId}) =>
      col('grocery_list').doc(id).set({
        'name': name,
        'category': 'Kød',
        'quantity': quantity,
        'unit': unit,
        'isChecked': isChecked,
        'source': source,
        'sortOrder': 7,
        if (recurringId != null) 'recurringId': recurringId,
      });

  setUp(() {
    fs = _Firestore();
    household = _Household(MealType.values);
    now = DateTime(2026, 10, 15, 12);
    recipes = [_recipe('a'), _recipe('b')];
  });

  ProviderContainer container(
      {Duration readTimeout = const Duration(milliseconds: 20)}) {
    final c = ProviderContainer(overrides: [
      householdProvider.overrideWith((ref) => household),
      mealPlanProvider.overrideWith(() => MealPlanNotifier(firestore: fs)),
      groceryListProvider.overrideWith(
          () => GroceryListNotifier(firestore: fs, readTimeout: readTimeout)),
      recipesProvider.overrideWith(() => _Recipes(recipes)),
      clockProvider.overrideWithValue(() => now),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  Future<ProviderContainer> ready({bool listLoaded = false}) async {
    final c = container();
    await c.read(recipesProvider.future);
    await c.read(mealPlanProvider.future);
    if (listLoaded) await c.read(groceryListProvider.future);
    return c;
  }

  ShoppingTransfer? transfer(ProviderContainer c) =>
      c.read(mealPlanProvider.notifier).transferToShoppingList();

  /// Overfører og venter på serveren.
  Future<({int added, int updated})> run(ProviderContainer c) async {
    final t = transfer(c)!;
    final counts = await t.placed;
    await t.saved;
    return counts!;
  }

  for (final listLoaded in [true, false]) {
    test('to retter og en linje giver én linje (liste hentet: $listLoaded)',
        () async {
      await seedTwoDishes();
      await seedLine('x');
      final c = await ready(listLoaded: listLoaded);

      expect(await run(c), (added: 0, updated: 1));

      final docs = (await col('grocery_list').get()).docs;
      expect(docs.map((d) => d.id), ['x']);
      expect(docs.single['quantity'], '500');
      expect(docs.single['source'], 'manual');
      expect(docs.single['sortOrder'], 7);
      final history = (await col('item_history').get()).docs;
      expect(history.single['useCount'], 2);
    });
  }

  test('ens varer i ugen samles og tælles som én ny', () async {
    await seedTwoDishes();
    final c = await ready();

    expect(await run(c), (added: 1, updated: 0));
    expect((await lines()).single['quantity'], '400');
  });

  test('de skrevne felter', () async {
    await seedTwoDishes();
    final c = await ready();
    await run(c);

    final line = (await lines()).single;
    expect(line, {
      'name': 'Hakket oksekød',
      'category': 'Kød',
      'quantity': '400',
      'unit': 'g',
      'imageUrl': null,
      'source': 'meal_plan',
      'isChecked': false,
      'createdAt': isA<int>(),
      'sortOrder': line['createdAt'],
    });
  });

  test('krydset linje, fast vare og anden enhed får ikke lagt oveni', () async {
    await seedTwoDishes();
    await seedLine('checked', isChecked: true);
    await seedLine('recurring',
        source: 'recurring', recurringId: 'r', quantity: '1');
    await seedLine('kg', unit: 'kg', quantity: '2');
    final c = await ready(listLoaded: true);

    expect(await run(c), (added: 1, updated: 0));

    final all = await lines();
    expect(all.map((l) => l['quantity']),
        unorderedEquals(['100', '1', '2', '400']));
  });

  test('skjulte måltider (mealTypes) overføres også', () async {
    household = _Household([MealType.dinner]);
    recipes = [
      for (final id in ['a', 'b', 'c', 'd']) _recipe(id)
    ];
    await seedPlan({
      'Mandag': {
        'breakfast': slot('a'),
        'lunch': slot('b'),
        'dinner': slot('c'),
        'snack': slot('d'),
      },
    });
    final c = await ready();
    await run(c);

    expect((await lines()).single['quantity'], '800');
  });

  test('en stor uge skrives i ét batch, og madplanen røres ikke', () async {
    final days = [
      'Mandag',
      'Tirsdag',
      'Onsdag',
      'Torsdag',
      'Fredag',
      'Lørdag',
      'Søndag'
    ];
    recipes = [
      _recipe('a', [for (var i = 0; i < 20; i++) _ing('Vare $i', quantity: 1)])
    ];
    await seedPlan({
      for (final day in days)
        day: {
          for (final key in ['breakfast', 'lunch', 'dinner', 'snack'])
            key: slot('a')
        }
    });
    final before = (await col('meal_plans').get()).docs.single.data();
    // Fake-databasen afviser over 500 skrivninger i en batch (det gør
    // Firestore ikke), så her ses der kun på, hvad der sendes.
    fs.onCommit = () async {};
    final c = await ready();

    expect(await run(c), (added: 20, updated: 0));

    expect(fs.commits, 1);
    final sent = fs.written.where((w) => w.containsKey('isChecked'));
    expect(sent.map((w) => w['quantity']), List.filled(20, '28'));
    // Dertil én historikskrivning pr. ingrediens.
    expect(fs.written, hasLength(20 + 28 * 20));
    final plans = (await col('meal_plans').get()).docs;
    expect(plans.single.data(), before);
  });

  for (final failCache in [false, true]) {
    test(
        'svarer serveren ikke, overføres der alligevel '
        '(lokal kopi fejler: $failCache)', () async {
      await seedTwoDishes();
      await seedLine('x');
      fs.onServerRead = () => Completer<void>().future;
      fs.failCacheRead = failCache;
      final c = await ready();

      final counts = await run(c).timeout(const Duration(seconds: 2));
      fs.onServerRead = null;

      expect(
          counts, failCache ? (added: 1, updated: 0) : (added: 0, updated: 1));
      expect((await lines()).map((l) => l['quantity']),
          unorderedEquals(failCache ? ['100', '400'] : ['500']));
    });
  }

  test('fejler læsningen på serveren, bruges den lokale kopi', () async {
    await seedTwoDishes();
    await seedLine('x');
    fs.onServerRead = () async => throw StateError('offline');
    final c = await ready();

    await run(c);
    fs.onServerRead = null;

    expect((await lines()).single['quantity'], '500');
  });

  test('offline (commit bliver aldrig færdig) bliver placed stadig færdig',
      () async {
    await seedTwoDishes();
    fs.onCommit = () => Completer<void>().future;
    final c = await ready(listLoaded: true);

    final counts =
        await transfer(c)!.placed.timeout(const Duration(seconds: 2));

    expect(counts, (added: 1, updated: 0));
  });

  test('to hurtige tryk giver én overførsel', () async {
    await seedTwoDishes();
    final c = await ready();

    final first = transfer(c)!;
    expect(transfer(c), isNull);
    await first.saved;
    now = now.add(const Duration(seconds: 1));
    expect(transfer(c), isNull);
    // Uret stillet tilbage tæller også som "lige før".
    now = now.subtract(const Duration(seconds: 2));
    expect(transfer(c), isNull);

    expect(fs.commits, 1);
    expect((await lines()).single['quantity'], '400');
  });

  test('stadig i gang efter 2 sekunder: trykket ignoreres', () async {
    await seedTwoDishes();
    final gate = Completer<void>();
    fs.onServerRead = () => gate.future;
    final c = container(readTimeout: const Duration(seconds: 30));
    await c.read(recipesProvider.future);
    await c.read(mealPlanProvider.future);

    final first = transfer(c)!;
    now = now.add(const Duration(seconds: 10));
    expect(transfer(c), isNull);
    gate.complete();
    await first.saved;
    // Et tryk lige efter, at varerne landede, er også et dobbelttryk.
    now = now.add(const Duration(seconds: 1));
    expect(transfer(c), isNull);
    expect(fs.commits, 1);
    now = now.add(const Duration(seconds: 2));
    expect(transfer(c), isNotNull);
  });

  test('overfører man igen bagefter, lægges mængderne til', () async {
    await seedTwoDishes();
    final c = await ready(listLoaded: true);

    await run(c);
    now = now.add(const Duration(seconds: 3));
    expect(await run(c), (added: 0, updated: 1));

    expect((await lines()).single['quantity'], '800');
  });

  test('en anden uge kan overføres med det samme', () async {
    await seedTwoDishes();
    await col('meal_plans').doc('2026-10-19').set({
      'days': {
        'Mandag': {'dinner': slot('a')}
      }
    });
    final c = await ready(listLoaded: true);
    c.listen(mealPlanProvider, (_, __) {});

    await run(c);
    c.read(weekOffsetProvider.notifier).state = 1;
    await c.read(mealPlanProvider.future);
    await run(c);

    expect((await lines()).single['quantity'], '600');
  });

  test('en tom uge spærrer ikke for næste tryk', () async {
    final c = await ready();
    c.listen(mealPlanProvider, (_, __) {});
    expect(await run(c), (added: 0, updated: 0));

    await seedTwoDishes();
    await pumpEventQueue();

    expect(await run(c), (added: 1, updated: 0));
  });

  test('afvist af serveren: der kan prøves igen med det samme', () async {
    await seedTwoDishes();
    fs.onCommit = () async => throw FirebaseException(
        plugin: 'cloud_firestore', code: 'permission-denied');
    final c = await ready(listLoaded: true);

    await expectLater(transfer(c)!.saved, throwsA(isA<FirebaseException>()));
    await pumpEventQueue();

    expect(await run(c), (added: 1, updated: 0));
  });

  test('fejl før skrivningen: placed er null, og der kan prøves igen',
      () async {
    await seedTwoDishes();
    fs.failBatch = true;
    final c = await ready(listLoaded: true);

    final failed = transfer(c)!;
    failed.saved.ignore();
    expect(await failed.placed, isNull);
    await pumpEventQueue();

    expect(await run(c), (added: 1, updated: 0));
  });

  test('under skift af uge overføres intet', () async {
    await seedTwoDishes();
    final c = await ready();
    c.listen(mealPlanProvider, (_, __) {});

    c.read(weekOffsetProvider.notifier).state = 1;
    expect(c.read(mealPlanProvider).isLoading, isTrue);
    expect(c.read(mealPlanProvider.notifier).canTransfer, isFalse);

    expect(await run(c), (added: 0, updated: 0));
    expect(fs.commits, 0);
  });

  test('skifter husstanden imens, skrives der kun til den oprindelige',
      () async {
    await seedTwoDishes();
    final gate = Completer<void>();
    fs.onServerRead = () => gate.future;
    final c = container(readTimeout: const Duration(seconds: 30));
    await c.read(recipesProvider.future);
    await c.read(mealPlanProvider.future);

    final t = transfer(c)!;
    await pumpEventQueue();
    household.move('h2');
    gate.complete();
    await t.saved;

    expect((await lines()).single['quantity'], '400');
    expect(await lines('h2'), isEmpty);
    expect((await col('item_history', 'h2').get()).docs, isEmpty);
  });

  test('beskeden', () {
    expect(transferMessage(3, 0), '3 varer tilføjet til indkøbslisten');
    expect(transferMessage(1, 0), '1 vare tilføjet til indkøbslisten');
    expect(transferMessage(0, 2), '2 varer opdateret på indkøbslisten');
    expect(transferMessage(0, 1), '1 vare opdateret på indkøbslisten');
    expect(transferMessage(3, 1),
        '3 varer tilføjet og 1 opdateret på indkøbslisten');
    expect(transferMessage(1, 2),
        '1 vare tilføjet og 2 opdateret på indkøbslisten');
    expect(transferMessage(0, 0), 'Ingen varer at overføre');
  });

  group('SnackBar', () {
    const failure = 'Kunne ikke overføre varerne. Tjek din forbindelse.';

    Future<void> settle(WidgetTester t) async {
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 200));
      }
    }

    Future<void> tapTransfer(WidgetTester tester,
        {bool recipesLoaded = true}) async {
      await initializeDateFormatting('da_DK');
      await tester.binding.setSurfaceSize(const Size(390, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final user = _User();
      when(() => user.displayName).thenReturn('Mette');
      when(() => user.photoURL).thenReturn(null);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          authProvider.overrideWith((ref) => _Auth(AuthState(user: user))),
          householdProvider.overrideWith((ref) => household),
          mealPlanProvider.overrideWith(() => MealPlanNotifier(firestore: fs)),
          groceryListProvider
              .overrideWith(() => GroceryListNotifier(firestore: fs)),
          recipesProvider
              .overrideWith(() => _Recipes(recipesLoaded ? recipes : null)),
          clockProvider.overrideWithValue(() => now),
        ],
        child: MaterialApp(
            theme: AppTheme.lightTheme, home: const MealPlanScreen()),
      ));
      await settle(tester);
      await tester.tap(find.text('Overfør til indkøb'));
      await settle(tester);
    }

    testWidgets('viser hvad der skete', (tester) async {
      await seedTwoDishes();
      await seedLine('x');

      await tapTransfer(tester);

      expect(find.text('1 vare opdateret på indkøbslisten'), findsOneWidget);
      expect(find.text(failure), findsNothing);
    });

    testWidgets('vises uden at vente på serveren', (tester) async {
      await seedTwoDishes();
      fs.onCommit = () => Completer<void>().future;

      await tapTransfer(tester);

      expect(find.text('1 vare tilføjet til indkøbslisten'), findsOneWidget);
    });

    testWidgets('viser en fejl, når serveren afviser', (tester) async {
      await seedTwoDishes();
      final gate = Completer<void>();
      fs.onCommit = () => gate.future;
      await tapTransfer(tester);

      gate.completeError(FirebaseException(
          plugin: 'cloud_firestore', code: 'permission-denied'));
      await settle(tester);

      expect(find.text(failure), findsOneWidget);
      expect(find.text('1 vare tilføjet til indkøbslisten'), findsNothing);
    });

    testWidgets('er opskrifterne ikke hentet, siges det', (tester) async {
      await seedTwoDishes();

      await tapTransfer(tester, recipesLoaded: false);

      expect(find.text('Madplanen er ikke hentet endnu. Prøv igen om lidt.'),
          findsOneWidget);
      expect(fs.commits, 0);
    });

    testWidgets('en slettet opskrift spærrer ikke for resten', (tester) async {
      await seedTwoDishes();
      recipes = [_recipe('a')];

      await tapTransfer(tester);

      expect(find.text('1 vare tilføjet til indkøbslisten'), findsOneWidget);
    });

    testWidgets('viser en fejl, når intet blev skrevet', (tester) async {
      await seedTwoDishes();
      fs.failBatch = true;

      await tapTransfer(tester);

      expect(find.text(failure), findsOneWidget);
      expect(find.textContaining('indkøbslisten'), findsNothing);
    });
  });
}
