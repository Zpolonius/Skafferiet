// Standardvarerne (#74) i appen: hurtig-tilføj, "Tilføj vare" og udbyderen,
// der blander dem med husstandens historik.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skafferiet/core/models/item_history.dart';
import 'package:skafferiet/core/theme/app_theme.dart';
import 'package:skafferiet/features/grocery/grocery_provider.dart';
import 'package:skafferiet/features/grocery/item_history_provider.dart';
import 'package:skafferiet/features/grocery/quick_add_field.dart';
import 'package:skafferiet/features/pantry/pantry_add_field.dart';
import 'package:skafferiet/features/profile/household_provider.dart';
import 'package:skafferiet/shared/widgets/add_grocery_item_sheet.dart';

class _Household extends StateNotifier<HouseholdState>
    with Mock
    implements HouseholdNotifier {
  _Household() : super(HouseholdState(householdId: 'h1'));
}

/// En historik, testen selv styrer: intet kommer, før der sendes noget.
class _Repo implements ItemHistoryRepository {
  StreamController<List<ItemHistoryEntry>> controller =
      StreamController<List<ItemHistoryEntry>>();
  bool _used = false;

  @override
  Stream<List<ItemHistoryEntry>> watch(String householdId) {
    // En ny strøm pr. abonnement (ved genindlæsning).
    if (_used) controller = StreamController<List<ItemHistoryEntry>>();
    _used = true;
    return controller.stream;
  }

  @override
  Future<void> remove(String householdId, String key) async {}

  @override
  Future<void> restore(String householdId, ItemHistoryEntry entry) async {}
}

const _milkHistory = ItemHistoryEntry(
  key: 'mælk',
  name: 'Mælk',
  category: 'Drikkevarer',
  unit: 'pk',
  quantity: '3',
);

void main() {
  late FakeFirebaseFirestore fs;

  CollectionReference<Map<String, dynamic>> col(String name) =>
      fs.collection('households').doc('h1').collection(name);

  ProviderContainer makeContainer([ItemHistoryRepository? repo]) {
    final container = ProviderContainer(overrides: [
      householdProvider.overrideWith((ref) => _Household()),
      groceryListProvider
          .overrideWith(() => GroceryListNotifier(firestore: fs)),
      itemHistoryRepositoryProvider.overrideWithValue(
          repo ?? FirestoreItemHistoryRepository(firestore: fs)),
    ]);
    addTearDown(container.dispose);
    return container;
  }

  setUp(() => fs = FakeFirebaseFirestore());

  Future<void> pump(WidgetTester tester, Widget child,
      [ProviderContainer? container]) async {
    await tester.binding.setSurfaceSize(const Size(400, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container ?? makeContainer(),
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: SingleChildScrollView(child: child),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> pumpQuickAdd(WidgetTester tester,
      [ProviderContainer? container]) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await pump(tester, QuickAddField(controller: controller), container);
  }

  Finder nameField() => find.byType(TextField).first;
  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(nameField(), text);
    await tester.pumpAndSettle();
  }

  Finder quantityField() => find.widgetWithText(TextField, 'Mængde');
  String quantity(WidgetTester tester) =>
      tester.widget<TextField>(quantityField()).controller!.text;
  String unit(WidgetTester tester) => tester
      .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
      .value!;
  String category(WidgetTester tester) => (tester
          .widgetList<ChoiceChip>(find.byType(ChoiceChip))
          .singleWhere((c) => c.selected)
          .label as Text)
      .data!;
  (String, String, String) fields(WidgetTester tester) =>
      (category(tester), quantity(tester), unit(tester));

  Future<void> tapAdd(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Tilføj til liste'));
    await tester.tap(find.text('Tilføj til liste'));
    await tester.pumpAndSettle();
  }

  Future<List<(Object?, Object?, Object?, Object?)>> stored() async => [
        for (final d in (await col('grocery_list').get()).docs)
          (
            d.data()['name'],
            d.data()['category'],
            d.data()['quantity'],
            d.data()['unit']
          )
      ];

  group('udbyderen', () {
    late _Repo repo;
    late ProviderContainer container;
    late List<List<ItemHistoryEntry>> seen;

    setUp(() {
      repo = _Repo();
      container = makeContainer(repo);
      seen = [];
      container.listen(knownItemsProvider, (_, v) => seen.add(v),
          fireImmediately: true);
    });

    bool hasCatalog() =>
        container.read(knownItemsProvider).any((e) => e.fromCatalog);

    test('intet katalog, mens historikken hentes', () async {
      await pumpEventQueue();
      expect(container.read(knownItemsProvider), isEmpty);
    });

    test('en tom historik giver kataloget', () async {
      repo.controller.add([]);
      await pumpEventQueue();
      expect(hasCatalog(), isTrue);
    });

    test('en fejl fjerner kataloget igen og giver besked', () async {
      repo.controller.add([]);
      await pumpEventQueue();
      repo.controller.addError(Exception('permission-denied'));
      await pumpEventQueue();
      expect(container.read(knownItemsProvider), isEmpty);
      expect(seen.last, isEmpty);
    });

    test('en fejl som det første giver heller intet katalog', () async {
      repo.controller.addError(Exception('permission-denied'));
      await pumpEventQueue();
      expect(hasCatalog(), isFalse);
    });

    test('ved genindlæsning vises kun den historik, vi har', () async {
      repo.controller.add([_milkHistory]);
      await pumpEventQueue();
      expect(hasCatalog(), isTrue);
      container.invalidate(itemHistoryProvider);
      await pumpEventQueue();
      expect(container.read(knownItemsProvider), [_milkHistory]);
      repo.controller.add([_milkHistory]);
      await pumpEventQueue();
      expect(hasCatalog(), isTrue);
    });
  });

  group('hurtig-tilføj', () {
    testWidgets('"mæ" viser Mælk · Mejeri · 1 l uden ×', (tester) async {
      await pumpQuickAdd(tester);
      await type(tester, 'mæ');
      expect(find.bySemanticsLabel('Brug vare: Mælk, Mejeri · 1 l'),
          findsOneWidget);
      expect(find.byTooltip('Fjern forslag'), findsNothing);
      expect(
          find.bySemanticsLabel(RegExp('Brug tidligere vare')), findsNothing);
    });

    testWidgets('skrevet helt ud får varen kategori og enhed', (tester) async {
      await pumpQuickAdd(tester);
      await type(tester, '2 mælk');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(await stored(), [('Mælk', 'Mejeri', '2', 'l')]);
    });

    testWidgets('intet skrives, før varen bruges', (tester) async {
      await pumpQuickAdd(tester);
      await type(tester, 'mæ');
      expect((await col('item_history').get()).docs, isEmpty);
    });

    testWidgets('Fortryd på en katalogvare sletter linjen og historikken',
        (tester) async {
      await pumpQuickAdd(tester);
      await type(tester, 'mæ');
      await tester.tap(find.bySemanticsLabel('Brug vare: Mælk, Mejeri · 1 l'));
      await tester.pumpAndSettle();
      expect(await stored(), [('Mælk', 'Mejeri', '1', 'l')]);
      expect((await col('item_history').get()).docs.single.id, 'mælk');

      await tester.tap(find.text('Fortryd'));
      await tester.pumpAndSettle();
      expect(await stored(), isEmpty);
      expect((await col('item_history').get()).docs, isEmpty);
    });

    testWidgets('"Flere valg" med "2 mælk" giver 2 l i Mejeri', (tester) async {
      await pumpQuickAdd(tester);
      await type(tester, '2 mælk');
      await tester.tap(find.byTooltip('Flere valg'));
      await tester.pumpAndSettle();
      final sheet = find.byType(AddGroceryItemSheet);
      final dropdown = tester.widget<DropdownButton<String>>(find.descendant(
          of: sheet, matching: find.byType(DropdownButton<String>)));
      expect(dropdown.value, 'l');
      await tapAdd(tester);
      expect(await stored(), [('Mælk', 'Mejeri', '2', 'l')]);
    });

    testWidgets(
        'fjernes en vare, der også er standardvare, siges det, og '
        'Fortryd bringer historikken tilbage', (tester) async {
      await col('item_history').doc('mælk').set({
        'name': 'Mælk',
        'category': 'Drikkevarer',
        'useCount': 4,
        'lastUsed': Timestamp.fromDate(DateTime(2026, 5, 1)),
      });
      await pumpQuickAdd(tester);
      await type(tester, 'mæ');
      expect(find.bySemanticsLabel('Brug tidligere vare: Mælk, Drikkevarer'),
          findsOneWidget);

      await tester.tap(find.byTooltip('Fjern forslag'));
      await tester.pumpAndSettle();
      expect(find.text('Forslag nulstillet'), findsOneWidget);
      expect(find.bySemanticsLabel('Brug vare: Mælk, Mejeri · 1 l'),
          findsOneWidget);
      expect(find.byTooltip('Fjern forslag'), findsNothing);

      await tester.tap(find.text('Fortryd'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Brug tidligere vare: Mælk, Drikkevarer'),
          findsOneWidget);
      expect(
          find.bySemanticsLabel('Brug vare: Mælk, Mejeri · 1 l'), findsNothing);
      final doc = (await col('item_history').doc('mælk').get()).data()!;
      expect((doc['category'], doc['useCount']), ('Drikkevarer', 4));
    });
  });

  group('Tilføj vare', () {
    testWidgets('"mæ" viser Mælk uden ×', (tester) async {
      await pump(tester, const AddGroceryItemSheet());
      await type(tester, 'mæ');
      expect(find.bySemanticsLabel('Brug vare: Mælk, Mejeri · 1 l'),
          findsOneWidget);
      expect(find.byTooltip('Fjern forslag'), findsNothing);
    });

    testWidgets('en kendt vare skrevet helt ud udfylder felterne',
        (tester) async {
      await pump(tester, const AddGroceryItemSheet());
      await type(tester, 'æg');
      expect(fields(tester), ('Mejeri', '10', 'stk'));
      await type(tester, 'mælk');
      expect(fields(tester), ('Mejeri', '1', 'l'));
      await tapAdd(tester);
      expect(await stored(), [('Mælk', 'Mejeri', '1', 'l')]);
    });

    testWidgets('matcher navnet ikke længere, går felterne tilbage',
        (tester) async {
      await pump(tester, const AddGroceryItemSheet());
      await type(tester, 'Ost');
      expect(fields(tester), ('Mejeri', '1', 'pk'));
      await type(tester, 'Ostehaps');
      expect(fields(tester), ('Frugt & Grønt', '1', 'stk'));
    });

    testWidgets('felter brugeren har sat, røres ikke', (tester) async {
      await pump(tester, const AddGroceryItemSheet());
      await tester.tap(find.widgetWithText(ChoiceChip, 'Frost'));
      await tester.enterText(quantityField(), '7');
      await type(tester, 'mælk');
      expect(fields(tester), ('Frost', '7', 'l'));
      await type(tester, 'mælkx');
      expect(fields(tester), ('Frost', '7', 'stk'));
    });

    testWidgets('en valgt enhed røres ikke', (tester) async {
      await pump(tester, const AddGroceryItemSheet());
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('kg').last);
      await tester.pumpAndSettle();
      await type(tester, 'mælk');
      expect(fields(tester), ('Mejeri', '1', 'kg'));
    });

    testWidgets('et tryk på et forslag bliver det nye udgangspunkt',
        (tester) async {
      await pump(tester, const AddGroceryItemSheet());
      await tester.tap(find.widgetWithText(ChoiceChip, 'Frost'));
      await type(tester, 'mæ');
      await tester.tap(find.bySemanticsLabel('Brug vare: Mælk, Mejeri · 1 l'));
      await tester.pumpAndSettle();
      expect(fields(tester), ('Mejeri', '1', 'l'));
      await type(tester, 'Noget andet');
      expect(fields(tester), ('Mejeri', '1', 'l'));
      await type(tester, 'æg');
      expect(fields(tester), ('Mejeri', '10', 'stk'));
    });

    testWidgets('historik, der kommer efter man har skrevet, udfylder',
        (tester) async {
      final repo = _Repo();
      final container = makeContainer(repo);
      await pump(tester, const AddGroceryItemSheet(), container);
      await type(tester, 'mælk');
      expect(fields(tester), ('Frugt & Grønt', '1', 'stk'));
      repo.controller.add([_milkHistory]);
      await tester.pumpAndSettle();
      expect(fields(tester), ('Drikkevarer', '3', 'pk'));
    });

    testWidgets('et forudfyldt navn udfyldes straks', (tester) async {
      final container = makeContainer();
      container.listen(knownItemsProvider, (_, __) {});
      await tester.pump();
      await pump(
          tester, const AddGroceryItemSheet(initialName: 'Mælk'), container);
      expect(fields(tester), ('Mejeri', '1', 'l'));
    });
  });

  testWidgets('beskeden om nulstilling kan ses helt over arket', (tester) async {
    await col('item_history').doc('madlavningsfløde').set({
      'name': 'Madlavningsfløde',
      'category': 'Mejeri',
      'useCount': 1,
      'lastUsed': Timestamp.fromDate(DateTime(2026, 5, 1)),
    });
    // Testskriften er bred: 640 px svarer omtrent til en smal telefon.
    await tester.binding.setSurfaceSize(const Size(640, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(UncontrolledProviderScope(
      container: makeContainer(),
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        home: const Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: AddGroceryItemSheet(),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await type(tester, 'madl');
    await tester.tap(find.byTooltip('Fjern forslag'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final text = find.text('Forslag nulstillet');
    expect(tester.getRect(text).top, greaterThanOrEqualTo(0));
    expect(find.text('Fortryd').hitTestable(), findsOneWidget);
  });

  testWidgets('Køleskabets felt viser ingen standardvarer', (tester) async {
    await pump(tester, const PantryAddField());
    await type(tester, 'mæ');
    expect(find.text('Mælk'), findsNothing);
  });
}
