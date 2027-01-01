import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skafferiet/core/models/grocery_item.dart';
import 'package:skafferiet/core/models/recipe.dart';
import 'package:skafferiet/core/theme/app_theme.dart';
import 'package:skafferiet/features/grocery/grocery_merge.dart';
import 'package:skafferiet/features/grocery/grocery_provider.dart';
import 'package:skafferiet/features/profile/household_provider.dart';
import 'package:skafferiet/features/recipes/recipe_detail_screen.dart';

class _Household extends StateNotifier<HouseholdState>
    with Mock
    implements HouseholdNotifier {
  _Household() : super(HouseholdState(householdId: 'h1'));
}

class _Recording extends StreamNotifier<List<GroceryItem>>
    with Mock
    implements GroceryListNotifier {
  final calls = <List<GroceryItem>>[];

  @override
  Stream<List<GroceryItem>> build() => Stream.value(const []);

  @override
  Future<void> addItems(List<GroceryItem> items) async {
    calls.add(items);
    throw _error('unavailable');
  }
}

GroceryItem _item(String name,
        {String quantity = '1',
        String? unit = 'l',
        String source = 'manual',
        String? imageUrl}) =>
    GroceryItem(
      id: 'x',
      name: name,
      category: 'Mejeri',
      quantity: quantity,
      unit: unit,
      source: source,
      imageUrl: imageUrl,
      createdAt: DateTime(2026),
    );

/// Fake hvor batchens kvittering kan styres, ligesom ved offline og afvisning.
class _Firestore extends FakeFirebaseFirestore {
  int commits = 0;

  /// Får den næste `commit` i stedet for den almindelige.
  Future<void> Function(Future<void> Function() apply)? onCommit;

  @override
  WriteBatch batch() => _Batch(this, super.batch());
}

class _Batch implements WriteBatch {
  final _Firestore fs;
  final WriteBatch inner;
  _Batch(this.fs, this.inner);

  @override
  Future<void> commit() {
    fs.commits++;
    final hook = fs.onCommit;
    fs.onCommit = null;
    return hook == null ? inner.commit() : hook(inner.commit);
  }

  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) =>
      inner.set(document, data, options);

  @override
  void update<T>(DocumentReference<T> document, T data) =>
      inner.update(document, data);

  @override
  void delete(DocumentReference document) => inner.delete(document);
}

FirebaseException _error(String code) =>
    FirebaseException(plugin: 'cloud_firestore', code: code);

void main() {
  late _Firestore fs;
  late ProviderContainer container;

  CollectionReference<Map<String, dynamic>> col(String name) =>
      fs.collection('households').doc('h1').collection(name);

  Future<List<Map<String, dynamic>>> lines() async =>
      [for (final d in (await col('grocery_list').get()).docs) d.data()];

  ProviderContainer makeContainer() {
    final c = ProviderContainer(overrides: [
      householdProvider.overrideWith((ref) => _Household()),
      groceryListProvider
          .overrideWith(() => GroceryListNotifier(firestore: fs)),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  Future<GroceryListNotifier> loaded() async {
    await container.read(groceryListProvider.future);
    return container.read(groceryListProvider.notifier);
  }

  setUp(() {
    fs = _Firestore();
    container = makeContainer();
  });

  Future<void> seed(String id,
          {String name = 'Mælk',
          String quantity = '1',
          String? unit = 'l',
          int? sortOrder,
          bool isChecked = false,
          String source = 'manual'}) =>
      col('grocery_list').doc(id).set({
        'name': name,
        'category': 'Mejeri',
        'quantity': quantity,
        'unit': unit,
        'isChecked': isChecked,
        'source': source,
        if (sortOrder != null) 'sortOrder': sortOrder,
      });

  Future<Map<String, dynamic>?> line(String id) async =>
      (await col('grocery_list').doc(id).get()).data();

  group('reglen', () {
    GroceryItem onList(
            {String name = 'Mælk',
            String quantity = '1',
            String? unit = 'l',
            bool isChecked = false,
            String source = 'manual',
            String? recurringId}) =>
        GroceryItem(
            id: 'a',
            name: name,
            category: 'Mejeri',
            quantity: quantity,
            unit: unit,
            isChecked: isChecked,
            source: source,
            recurringId: recurringId,
            createdAt: DateTime(2026));

    test('store bogstaver, mellemrum og manglende enheder', () {
      expect(
          mergedGroceryQuantity(
              onList(name: 'Hakket  oksekød', quantity: '1,5'),
              _item(' hakket OKSEKØD ')),
          '2,5');
      expect(
          mergedGroceryQuantity(onList(unit: null), _item('Mælk', unit: null)),
          '2');
    });

    test('egen linje', () {
      final milk = _item('Mælk');
      for (final l in [
        onList(name: 'Fløde'),
        onList(unit: 'dl'),
        onList(unit: null),
        onList(isChecked: true),
        onList(quantity: 'en rest'),
        onList(quantity: '9999999999'),
        onList(source: GroceryItem.sourceRecurring),
        onList(recurringId: 'r'),
      ]) {
        expect(mergedGroceryQuantity(l, milk), isNull, reason: '${l.toMap()}');
      }
      expect(mergedGroceryQuantity(onList(), _item('Mælk', quantity: '½')),
          isNull);
      expect(
          mergedGroceryQuantity(
              onList(), _item('Mælk', source: GroceryItem.sourceRecurring)),
          isNull);
    });

    test('fortryd', () {
      GroceryUndo undo(String current, {String? before, String added = '1'}) =>
          groceryUndo(
              current: current, written: '3', before: before, added: added);
      expect(undo('3'), isA<DeleteLine>());
      expect((undo('3', before: '2,0') as SetQuantity).quantity, '2,0');
      expect((undo('5', before: '2') as SetQuantity).quantity, '4');
      expect(undo('1', before: '2'), isA<LeaveLine>());
      expect(undo('0,5'), isA<DeleteLine>());
      expect(undo('lidt', before: '2'), isA<LeaveLine>());
    });
  });

  group('addItems', () {
    test('linjen beholder id, kilde, sortOrder og kategori', () async {
      await seed('a', sortOrder: 7, source: 'meal_plan');
      final n = await loaded();
      await n.addItem(_item('Mælk', imageUrl: 'http://billede'));
      expect((await col('grocery_list').get()).docs.single.id, 'a');
      expect(await line('a'), {
        'name': 'Mælk',
        'category': 'Mejeri',
        'quantity': '2',
        'unit': 'l',
        'isChecked': false,
        'source': 'meal_plan',
        'sortOrder': 7,
        'imageUrl': 'http://billede',
      });
    });

    test('et billede på linjen overskrives ikke', () async {
      final n = await loaded();
      await n.addItem(_item('Mælk', imageUrl: 'a'));
      await n.addItem(_item('Mælk', imageUrl: 'b'));
      expect((await lines()).single['imageUrl'], 'a');
    });

    test('kun den første passende linje ændres; dubletter røres ikke',
        () async {
      await seed('b', sortOrder: 2);
      await seed('a', sortOrder: 1);
      await seed('c', sortOrder: 0, isChecked: true);
      final n = await loaded();
      await n.addItem(_item('Mælk'));
      expect((await line('a'))!['quantity'], '2');
      expect((await line('b'))!['quantity'], '1');
      expect((await line('c'))!['quantity'], '1');
    });

    test('oveni en eksisterende linje uden await: 1 + 1 + 1 = 3', () async {
      await seed('a');
      final n = await loaded();
      await Future.wait([n.addItem(_item('Mælk')), n.addItem(_item('Mælk'))]);
      expect(await lines(), [containsPair('quantity', '3')]);
    });

    test('alle varer skrives i ét batch, og en tom liste skriver intet',
        () async {
      final n = await loaded();
      await n.addItems([]);
      expect(fs.commits, 0);
      await n.addItems([_item('Mælk'), _item('Smør'), _item('Mælk')]);
      expect(fs.commits, 1);
      expect(await lines(), hasLength(2));
      expect((await col('item_history').doc('mælk').get())['useCount'], 2);
    });

    test('er listen ikke hentet, får varen en ny linje', () async {
      await seed('a');
      await container.read(groceryListProvider.notifier).addItem(_item('Mælk'));
      expect(await lines(), hasLength(2));
    });

    test('er linjen slettet imens, læses der igen, og varen kommer på',
        () async {
      await seed('a');
      final n = await loaded();
      fs.onCommit = (_) async {
        await col('grocery_list').doc('a').delete();
        throw _error('not-found');
      };
      await n.addItem(_item('Mælk'));
      expect(fs.commits, 2);
      expect(await lines(), [containsPair('quantity', '1')]);
      expect((await col('item_history').doc('mælk').get())['useCount'], 1);
    });

    test('afvises andet forsøg også, får kalderen fejlen', () async {
      await seed('a');
      final n = await loaded();
      fs.onCommit = (_) async {
        fs.onCommit = (_) async => throw _error('not-found');
        throw _error('not-found');
      };
      await expectLater(
          n.addItem(_item('Mælk')), throwsA(isA<FirebaseException>()));
      expect(fs.commits, 2);
    });
  });

  group('fortryd', () {
    Future<Future<void> Function()> add(
        {String quantity = '1', bool known = true}) async {
      final n = await loaded();
      final (:saved, :undo) =
          n.addItemWithUndo(_item('Mælk', quantity: quantity), known: known);
      await saved;
      return undo;
    }

    test('efter sammenlægning gendannes linjen, også ved to tryk', () async {
      await seed('a', quantity: '1,50');
      final undo = await add();
      await Future.wait([undo(), undo()]);
      await undo();
      expect((await line('a'))!['quantity'], '1,50');
    });

    test('mængden er rettet imens: kun det tilføjede trækkes fra', () async {
      await seed('a');
      final undo = await add(quantity: '2');
      await col('grocery_list').doc('a').update({'quantity': '5'});
      await undo();
      expect((await line('a'))!['quantity'], '3');
    });

    test('er enheden rettet imens, røres linjen ikke', () async {
      await seed('a');
      final undo = await add();
      await col('grocery_list').doc('a').update({'unit': 'dl'});
      await undo();
      expect((await line('a'))!['quantity'], '2');
    });

    test('er linjen slettet imens, kommer den ikke igen', () async {
      await seed('a');
      final undo = await add();
      await col('grocery_list').doc('a').delete();
      await undo();
      expect(await lines(), isEmpty);
    });

    test('en linje vi selv oprettede fjernes', () async {
      final undo = await add();
      await undo();
      expect(await lines(), isEmpty);
    });

    test('er der lagt mere oveni en ny linje, forsvinder kun vores del',
        () async {
      final undo = await add();
      await container
          .read(groceryListProvider.notifier)
          .addItem(_item('Mælk', quantity: '2'));
      await undo();
      expect(await lines(), [containsPair('quantity', '2')]);
    });

    test('straks, uden serverens svar (offline), bruges den lokale kopi',
        () async {
      await seed('a');
      final n = await loaded();
      fs.onCommit = (apply) async {
        await apply();
        await Completer<void>().future;
      };
      final (saved: _, :undo) = n.addItemWithUndo(_item('Mælk'), known: false);
      await undo();
      expect((await line('a'))!['quantity'], '1');
      // Historikken rulles først tilbage, når den er skrevet.
      expect((await col('item_history').get()).docs, isEmpty);
    });

    test('blev tilføjelsen afvist, røres hverken listen eller historikken',
        () async {
      await seed('a');
      await col('item_history').doc('mælk').set({'useCount': 5});
      final n = await loaded();
      fs.onCommit = (_) async => throw _error('permission-denied');
      final (:saved, :undo) = n.addItemWithUndo(_item('Mælk'), known: true);
      await expectLater(saved, throwsA(isA<FirebaseException>()));
      await undo();
      expect((await line('a'))!['quantity'], '1');
      expect((await col('item_history').doc('mælk').get())['useCount'], 5);
    });

    test('efter et nyt forsøg rammer fortryd den nye linje', () async {
      await seed('a');
      final n = await loaded();
      fs.onCommit = (_) async {
        await col('grocery_list').doc('a').delete();
        throw _error('not-found');
      };
      final (:saved, :undo) = n.addItemWithUndo(_item('Mælk'), known: true);
      await saved;
      expect(await lines(), hasLength(1));
      await undo();
      expect(await lines(), isEmpty);
    });
  });

  testWidgets('opskriftens knap lægger alt på i ét kald til addItems',
      (tester) async {
    final grocery = _Recording();
    await tester.pumpWidget(ProviderScope(
      overrides: [groceryListProvider.overrideWith(() => grocery)],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => addRecipeIngredientsToShoppingList(
                  context,
                  ref,
                  Recipe(
                    id: 'r',
                    title: 'r',
                    calories: 1,
                    time: '1 min',
                    category: RecipeCategory.aftensmad,
                    ingredients: [
                      Ingredient(
                          name: 'Æg',
                          quantity: 2,
                          unit: 'stk',
                          category: 'Andet'),
                      Ingredient(
                          name: 'Mel',
                          quantity: 1,
                          unit: 'kg',
                          category: 'Andet'),
                    ],
                  )),
              child: const Text('tilføj'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('tilføj'));
    await tester.pump();
    expect(grocery.calls.single.map((i) => i.name), ['Æg', 'Mel']);
    await tester.pumpAndSettle();
    expect(find.textContaining('Kunne ikke tilføje ingredienserne'),
        findsOneWidget);
  });

  group('sammenlægning på indkøbslisten (#75)', () {
    test('samme vare to gange giver én linje med summen', () async {
      final n = await loaded();
      await n.addItem(_item('Mælk'));
      await n.addItem(_item('  mælk '));
      expect(await lines(), [containsPair('quantity', '2')]);
      expect((await col('item_history').doc('mælk').get())['useCount'], 2);
    });

    test('to tilføjelser uden await giver én linje', () async {
      final n = await loaded();
      await n.addItem(_item('Mælk'));
      await Future.wait([n.addItem(_item('Mælk')), n.addItem(_item('Mælk'))]);
      expect(await lines(), [containsPair('quantity', '3')]);
    });

    testWidgets('en opskrift tilføjet to gange fordobler ikke linjerne',
        (tester) async {
      final recipe = Recipe(
        id: 'r1',
        title: 'Pandekager',
        calories: 1,
        time: '30 min',
        category: RecipeCategory.aftensmad,
        ingredients: [
          Ingredient(name: 'Æg', quantity: 2, unit: 'stk', category: 'Andet'),
          Ingredient(name: 'Mælk', quantity: 5, unit: 'dl', category: 'Mejeri'),
          Ingredient(name: 'æg', quantity: 1, unit: 'stk', category: 'Andet'),
        ],
      );
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: Consumer(builder: (context, ref, _) {
              ref.watch(groceryListProvider);
              return TextButton(
                onPressed: () =>
                    addRecipeIngredientsToShoppingList(context, ref, recipe),
                child: const Text('tilføj'),
              );
            }),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.text('tilføj'));
        await tester.pumpAndSettle();
      }
      expect({for (final l in await lines()) l['name']: l['quantity']},
          {'Æg': '6', 'Mælk': '10'});
      expect(await lines(), hasLength(2));
    });
  });
}
