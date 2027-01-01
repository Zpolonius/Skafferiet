import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skafferiet/core/models/pantry_item.dart';
import 'package:skafferiet/core/theme/app_theme.dart';
import 'package:skafferiet/features/grocery/item_history_provider.dart';
import 'package:skafferiet/features/pantry/pantry_preview_card.dart';
import 'package:skafferiet/features/pantry/pantry_provider.dart';
import 'package:skafferiet/features/pantry/pantry_repository.dart';
import 'package:skafferiet/features/pantry/pantry_screen.dart';
import 'package:skafferiet/features/profile/household_provider.dart';

class _Household extends StateNotifier<HouseholdState>
    with Mock
    implements HouseholdNotifier {
  _Household() : super(HouseholdState(householdId: 'h1'));
}

/// Skrivninger der aldrig får svar (offline) eller fejler.
class _StubRepository implements PantryRepository {
  final List<PantryItem> items;
  final Future<void> Function() onWrite;
  final edits = <String>[];
  _StubRepository(this.items, this.onWrite);

  @override
  Stream<List<PantryItem>> watch(String householdId) => Stream.value(items);
  @override
  Future<void> add(String householdId,
          {required String name,
          required String quantity,
          required String? unit,
          required String category}) =>
      onWrite();
  @override
  Future<void> update(
      String householdId, PantryItem item, PantryItemEdit edit) {
    edits.add('${edit.name} ${edit.quantity} ${edit.unit} ${edit.category}');
    return onWrite();
  }

  @override
  Future<void> remove(String householdId, String id) => onWrite();
  @override
  Future<void> restore(String householdId, PantryItem item) => onWrite();
}

PantryItem item(String name,
        {String id = 'x',
        String quantity = '1',
        String? unit = 'l',
        String category = 'Mejeri'}) =>
    PantryItem(
      id: id,
      name: name,
      quantity: quantity,
      unit: unit,
      category: category,
      createdAt: DateTime(2027),
      updatedAt: DateTime(2027),
    );

void main() {
  test('grupperer i butiksrækkefølge og alfabetisk', () {
    final groups = groupPantryItems([
      item('Smør'),
      item('Ærter', category: 'Frost'),
      item('Mælk'),
      item('Æbler', category: 'Frugt & Grønt'),
      item('Dåsemad', category: 'Min hylde'),
    ]);
    expect(groups.keys, ['Frugt & Grønt', 'Mejeri', 'Frost', 'Min hylde']);
    expect(groups['Mejeri']!.map((i) => i.name), ['Mælk', 'Smør']);
  });

  test('fromMap tåler manglende felter og ignorerer navnløse', () {
    expect(PantryItem.fromMap('a', {'quantity': '1'}), isNull);
    final parsed = PantryItem.fromMap('a', {'name': 'Mælk', 'quantity': 2})!;
    expect(parsed.quantity, '');
    expect(parsed.category, 'Andet');
  });

  group('med Firestore', () {
    late FakeFirebaseFirestore fs;

    CollectionReference<Map<String, dynamic>> col(String name) =>
        fs.collection('households').doc('h1').collection(name);
    Future<List<Map<String, dynamic>>> stored() async =>
        (await col('pantry_items').get()).docs.map((d) => d.data()).toList();

    setUp(() {
      fs = FakeFirebaseFirestore();
    });

    Future<void> pump(WidgetTester tester,
        {PantryRepository? repo, double width = 400}) async {
      await tester.binding.setSurfaceSize(Size(width, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final router = GoRouter(routes: [
        GoRoute(
          path: '/',
          builder: (_, __) => const Scaffold(body: PantryPreviewCard()),
          routes: [
            GoRoute(path: 'pantry', builder: (_, __) => const PantryScreen()),
          ],
        ),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          householdProvider.overrideWith((ref) => _Household()),
          pantryRepositoryProvider.overrideWithValue(
              // Oprettes her, så dens kø kører i testens (falske) tid.
              repo ?? FirestorePantryRepository(firestore: fs)),
          itemHistoryRepositoryProvider
              .overrideWithValue(FirestoreItemHistoryRepository(firestore: fs)),
        ],
        child: MaterialApp.router(
            theme: AppTheme.lightTheme, routerConfig: router),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> open(WidgetTester tester,
        {PantryRepository? repo, double width = 400}) async {
      await pump(tester, repo: repo, width: width);
      await tester.tap(find.text('Køleskabet'));
      await tester.pumpAndSettle();
    }

    Future<void> submit(WidgetTester tester, String text) async {
      await tester.enterText(find.byType(TextField), text);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    test('samme vare to gange lige efter hinanden bliver én linje', () async {
      final repository = FirestorePantryRepository(firestore: fs);
      Future<void> add(String unit) => repository.add('h1',
          name: 'Mælk', quantity: '1', unit: unit, category: 'Mejeri');
      await Future.wait([add('l'), add('l'), add('dl')]);
      final items = await stored();
      expect(items.map((i) => '${i['quantity']} ${i['unit']}'),
          unorderedEquals(['2 l', '1 dl']));
    });

    testWidgets('åbnes fra kortet og viser en forklarende tom tilstand',
        (tester) async {
      await open(tester);
      expect(find.text('Køleskabet er tomt'), findsOneWidget);
      expect(find.textContaining('også frost og tørvarer'), findsOneWidget);
    });

    testWidgets('"2 l mælk" gemmes og vises, og feltet er klar til den næste',
        (tester) async {
      await open(tester);
      await submit(tester, '2 l mælk');
      final saved = (await stored()).single;
      expect(saved, containsPair('name', 'Mælk'));
      expect(saved, containsPair('quantity', '2'));
      expect(saved, containsPair('unit', 'l'));
      expect(saved, containsPair('category', 'Andet'));
      expect(find.text('Mælk'), findsOneWidget);
      expect(find.text('2 l'), findsOneWidget);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, isEmpty);
      expect(field.focusNode!.hasFocus, isTrue);
    });

    testWidgets('kendt vare får sin kategori, og historikken ændres ikke',
        (tester) async {
      final entry = {
        'name': 'Skyr',
        'category': 'Mejeri',
        'unit': 'g',
        'quantity': '500',
        'useCount': 3,
        'lastUsed': Timestamp.fromDate(DateTime(2026, 12)),
      };
      await col('item_history').doc('skyr').set(entry);
      await open(tester);

      await submit(tester, 'skyr');
      expect((await stored()).single, containsPair('category', 'Mejeri'));
      expect(find.text('Mejeri'), findsOneWidget);

      // Som forslag: lægges oveni, og kan ikke fjernes herfra.
      await tester.enterText(find.byType(TextField), 'sky');
      await tester.pumpAndSettle();
      expect(find.byTooltip('Fjern forslag'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('suggestion_skyr')));
      await tester.pumpAndSettle();
      expect((await stored()).single, containsPair('quantity', '1000'));
      expect((await col('item_history').doc('skyr').get()).data(), entry);
    });

    testWidgets('en vare fra en anden i husstanden dukker op live',
        (tester) async {
      await open(tester);
      await col('pantry_items').add(item('Smør').toMap());
      await tester.pumpAndSettle();
      expect(find.text('Smør'), findsOneWidget);
    });

    testWidgets('navn, mængde, enhed og kategori kan rettes', (tester) async {
      await col('pantry_items').doc('a').set(item('Mælk').toMap());
      await open(tester);
      await tester.tap(find.text('Mælk'));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const Key('pantry_edit_name')), 'Frosne ærter');
      await tester.enterText(
          find.byKey(const Key('pantry_edit_quantity')), '450');
      await tester.tap(find.byKey(const Key('pantry_edit_unit')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('g').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pantry_edit_category')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Frost').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gem'));
      await tester.pumpAndSettle();

      final saved = (await stored()).single;
      expect(saved['name'], 'Frosne ærter');
      expect(saved['quantity'], '450');
      expect(saved['unit'], 'g');
      expect(saved['category'], 'Frost');
      expect(saved['createdAt'], DateTime(2027).millisecondsSinceEpoch);
      expect(find.text('Frost'), findsOneWidget);
    });

    testWidgets('en enhed uden for listen crasher ikke, og tomt navn afvises',
        (tester) async {
      await col('pantry_items')
          .doc('a')
          .set(item('Hvidløg', unit: 'fed', category: 'Min hylde').toMap());
      await open(tester, width: 320);
      await tester.tap(find.text('Hvidløg'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('pantry_edit_name')), ' ');
      await tester.tap(find.text('Gem'));
      await tester.pumpAndSettle();
      expect(find.text('Navn må ikke være tomt'), findsOneWidget);
      expect((await stored()).single['name'], 'Hvidløg');
    });

    testWidgets('fjern og Fortryd giver præcis den samme vare tilbage',
        (tester) async {
      final data = item('Mælk', quantity: '2').toMap();
      await col('pantry_items').doc('a').set(data);
      await open(tester);
      await tester.tap(find.byTooltip('Fjern Mælk'));
      await tester.pumpAndSettle();
      expect(await stored(), isEmpty);
      expect(find.text('Køleskabet er tomt'), findsOneWidget);

      await tester.tap(find.text('Fortryd'));
      await tester.pumpAndSettle();
      expect((await col('pantry_items').doc('a').get()).data(), data);
      expect(find.text('Mælk'), findsOneWidget);
    });

    testWidgets('offline: dialogen lukker uden at vente på serveren',
        (tester) async {
      final repo =
          _StubRepository([item('Mælk')], () => Completer<void>().future);
      await open(tester, repo: repo);
      await tester.tap(find.text('Mælk'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gem'));
      await tester.pumpAndSettle();
      expect(find.text('Rediger vare'), findsNothing);
      expect(repo.edits, ['Mælk 1 l Mejeri']);
    });

    testWidgets('afviste skrivninger giver en besked på dansk', (tester) async {
      await open(tester,
          repo: _StubRepository(
              [item('Mælk')],
              () => Future.error(
                  FirebaseException(plugin: 'x', code: 'permission-denied'))));
      await submit(tester, 'brød');
      expect(find.text('Kunne ikke tilføje varen. Prøv igen.'), findsOneWidget);
      await tester.tap(find.text('Mælk'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gem'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Varen findes ikke længere'), findsOneWidget);
      await tester.tap(find.byTooltip('Fjern Mælk'));
      await tester.pumpAndSettle();
      expect(find.text('Kunne ikke fjerne varen. Prøv igen.'), findsOneWidget);
      expect(find.text('Fortryd'), findsNothing);
    });

    testWidgets('kortet på Hjem viser hvor mange varer der er', (tester) async {
      await pump(tester);
      expect(
          find.text('Hold styr på de madvarer, I har hjemme'), findsOneWidget);
      await col('pantry_items').add(item('Mælk').toMap());
      await tester.pumpAndSettle();
      expect(find.text('1 vare hjemme'), findsOneWidget);
    });
  });
}
