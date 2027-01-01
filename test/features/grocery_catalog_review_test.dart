// Gennemgang af #74: kapløb og kanttilfælde for standardvarerne – skift af
// husstand, fejl der går over, "Flere valg" mens historikken mangler, to hurtige
// tilføjelser, sammenlægning og en smal skærm med stor skrift.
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
import 'package:skafferiet/features/auth/auth_provider.dart';
import 'package:skafferiet/features/grocery/recurring/recurring_items_provider.dart';
import 'package:skafferiet/features/grocery/recurring/recurring_items_repository.dart';
import 'package:skafferiet/features/profile/household_provider.dart';
import 'package:skafferiet/shared/widgets/add_grocery_item_sheet.dart';

class _Household extends StateNotifier<HouseholdState>
    with Mock
    implements HouseholdNotifier {
  _Household() : super(HouseholdState(householdId: 'h1', shoppingWeekday: 6));

  void switchTo(String? id) => state = HouseholdState(householdId: id);
}

class _Auth extends StateNotifier<AuthState> with Mock implements AuthNotifier {
  _Auth() : super(AuthState());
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

  ProviderContainer makeContainer(
      [ItemHistoryRepository? repo, List<Override> more = const []]) {
    final container = ProviderContainer(overrides: [
      householdProvider.overrideWith((ref) => _Household()),
      groceryListProvider
          .overrideWith(() => GroceryListNotifier(firestore: fs)),
      itemHistoryRepositoryProvider.overrideWithValue(
          repo ?? FirestoreItemHistoryRepository(firestore: fs)),
      ...more,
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

  bool hasCatalog(ProviderContainer c) =>
      c.read(knownItemsProvider).any((e) => e.fromCatalog);

  group('udbyderen', () {
    test('efter skift af husstand mangler kataloget, til den nye er hentet',
        () async {
      final repo = _Repo();
      final c = makeContainer(repo);
      c.listen(knownItemsProvider, (_, __) {});
      repo.controller.add([]);
      await pumpEventQueue();
      expect(hasCatalog(c), isTrue);

      final household = c.read(householdProvider.notifier) as _Household;
      household.switchTo('h2');
      expect(hasCatalog(c), isFalse, reason: 'straks efter skiftet');
      await pumpEventQueue();
      expect(hasCatalog(c), isFalse);
      repo.controller.add([_milkHistory]);
      await pumpEventQueue();
      expect(hasCatalog(c), isTrue);
      expect(
          c
              .read(knownItemsProvider)
              .where((e) => e.key == 'mælk')
              .single
              .category,
          'Drikkevarer');

      household.switchTo(null);
      await pumpEventQueue();
      expect(c.read(knownItemsProvider), isEmpty);
    });

    test('en fejl der går over, giver kataloget tilbage', () async {
      final repo = _Repo();
      final c = makeContainer(repo);
      c.listen(knownItemsProvider, (_, __) {});
      repo.controller.addError(Exception('x'));
      await pumpEventQueue();
      expect(hasCatalog(c), isFalse);
      repo.controller.addError(Exception('igen'));
      await pumpEventQueue();
      expect(hasCatalog(c), isFalse);
      repo.controller.add([]);
      await pumpEventQueue();
      expect(hasCatalog(c), isTrue);
    });
  });

  group('"Flere valg"', () {
    Future<void> openSheet(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Flere valg'));
      await tester.pumpAndSettle();
    }

    testWidgets('historik, der kommer mens arket er åbent, udfylder resten',
        (tester) async {
      final repo = _Repo();
      await pumpQuickAdd(tester, makeContainer(repo));
      await type(tester, '2 mælk');
      await openSheet(tester);
      expect(fields(tester), ('Andet', '2', 'stk'));
      repo.controller.add([_milkHistory]);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // Mængden skrev brugeren selv.
      expect(fields(tester), ('Drikkevarer', '2', 'pk'));
    });

    testWidgets('"2 l mæ": navnet skrives færdigt, og 2 l bliver stående',
        (tester) async {
      await pumpQuickAdd(tester);
      await type(tester, '2 l mæ');
      await openSheet(tester);
      expect(fields(tester), ('Andet', '2', 'l'));
      await tester.enterText(
          find
              .descendant(
                  of: find.byType(AddGroceryItemSheet),
                  matching: find.byType(TextField))
              .first,
          'mælk');
      await tester.pumpAndSettle();
      expect(fields(tester), ('Mejeri', '2', 'l'));
    });

    testWidgets('en vare, hvis navn begynder med et tal, beholder sin mængde',
        (tester) async {
      await col('item_history').doc('2 minutes nudler').set({
        'name': '2 minutes nudler',
        'category': 'Kolonial',
        'unit': 'pk',
        'quantity': '4',
        'useCount': 1,
        'lastUsed': Timestamp.fromDate(DateTime(2026, 5, 1)),
      });
      await pumpQuickAdd(tester);
      await type(tester, '2 minutes nudler');
      await openSheet(tester);
      expect(fields(tester), ('Kolonial', '4', 'pk'));
      await tapAdd(tester);
      expect(await stored(), [('2 minutes nudler', 'Kolonial', '4', 'pk')]);
    });
  });

  testWidgets('to hurtige tilføjelser: Fortryd rammer kun den sidste',
      (tester) async {
    await pumpQuickAdd(tester);
    await tester.enterText(nameField(), 'mælk');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.enterText(nameField(), 'smør');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(await stored(), hasLength(2));
    await tester.tap(find.text('Fortryd'));
    await tester.pumpAndSettle();
    expect(await stored(), [('Mælk', 'Mejeri', '1', 'l')]);
    expect((await col('item_history').get()).docs.map((d) => d.id), ['mælk']);
  });

  testWidgets('to gange fra arket bliver til én linje (#75)', (tester) async {
    for (var i = 0; i < 2; i++) {
      await pumpQuickAdd(tester);
      await type(tester, 'mælk');
      await tester.tap(find.byTooltip('Flere valg'));
      await tester.pumpAndSettle();
      await tapAdd(tester);
      await tester.pumpWidget(const SizedBox());
    }
    expect(await stored(), [('Mælk', 'Mejeri', '2', 'l')]);
  });

  testWidgets('egne kategorier fra historikken er stadig i arket',
      (tester) async {
    await col('item_history').doc('bleer').set({
      'name': 'Bleer',
      'category': 'Baby',
      'useCount': 1,
      'lastUsed': Timestamp.fromDate(DateTime(2026, 5, 1)),
    });
    await pump(tester, const AddGroceryItemSheet());
    await type(tester, 'bleer');
    expect(fields(tester), ('Baby', '1', 'stk'));
    await type(tester, 'mælk');
    expect(fields(tester), ('Mejeri', '1', 'l'));
    expect(find.widgetWithText(ChoiceChip, 'Baby'), findsOneWidget);
  });

  testWidgets('fem forslag på en smal skærm med stor skrift', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpQuickAdd(tester);
    await tester.binding.setSurfaceSize(const Size(320, 1400));
    await type(tester, 'ka');
    expect(tester.takeException(), isNull);
    expect(find.bySemanticsLabel(RegExp('^Brug vare: ')), findsNWidgets(5));
  });

  testWidgets('"Gentag automatisk" gemmer standardvarens kategori og enhed',
      (tester) async {
    await pump(
        tester,
        const AddGroceryItemSheet(),
        makeContainer(null, [
          authProvider.overrideWith((ref) => _Auth()),
          recurringItemsRepositoryProvider.overrideWithValue(
              FirestoreRecurringItemsRepository(firestore: fs)),
        ]));
    await type(tester, 'mælk');
    final repeat = find.byKey(const Key('add_repeat_switch'));
    await tester.ensureVisible(repeat);
    await tester.pumpAndSettle();
    await tester.tap(repeat);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Gem som fast vare'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gem som fast vare'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(await stored(), [('Mælk', 'Mejeri', '1', 'l')]);
    final fixed = (await col('recurring_items').get()).docs.single.data();
    expect((fixed['category'], fixed['unit']), ('Mejeri', 'l'));
  });
}
