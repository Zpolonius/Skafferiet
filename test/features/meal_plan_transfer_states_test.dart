// #76: overførsel til indkøbslisten, når listen skifter tilstand imens:
// husstandsskift, genindlæsning og en samtidig tilføjelse. Plus mængder og
// enheder, der ikke uden videre kan lægges sammen.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skafferiet/core/models/grocery_item.dart';
import 'package:skafferiet/core/models/recipe.dart';
import 'package:skafferiet/features/grocery/grocery_provider.dart';
import 'package:skafferiet/features/grocery/recurring/recurring_items_provider.dart';
import 'package:skafferiet/features/meal_plan/meal_plan_provider.dart';
import 'package:skafferiet/features/profile/household_provider.dart';
import 'package:skafferiet/features/recipes/recipes_provider.dart';

class _Household extends StateNotifier<HouseholdState>
    implements HouseholdNotifier {
  _Household() : super(HouseholdState(householdId: 'h1'));
  void move(String id) => state = HouseholdState(householdId: id);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Recipes extends StreamNotifier<List<Recipe>> implements RecipesNotifier {
  _Recipes(this.ingredients);
  final List<Ingredient> ingredients;
  @override
  Stream<List<Recipe>> build() => Stream.value([
        Recipe(
          id: 'a',
          title: 'a',
          category: RecipeCategory.aftensmad,
          calories: 1,
          time: '1 min',
          ingredients: ingredients,
        ),
      ]);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Ingredient _ing(String name, double quantity, String unit) =>
    Ingredient(name: name, quantity: quantity, unit: unit, category: 'Kød');

void main() {
  final now = DateTime(2026, 10, 15, 12);
  late FakeFirebaseFirestore fs;
  late _Household household;

  CollectionReference<Map<String, dynamic>> col(String household, String name) =>
      fs.collection('households').doc(household).collection(name);

  Future<void> seedLine(
          String household, String id, String name, String quantity,
          [String? unit = 'g']) =>
      col(household, 'grocery_list').doc(id).set({
        'name': name,
        'category': 'Kød',
        'quantity': quantity,
        'unit': unit,
        'isChecked': false,
        'source': 'manual',
      });

  Future<List<String>> lines(String household) async => [
        for (final d in (await col(household, 'grocery_list').get()).docs)
          '${d['name']}|${d['quantity']}|${d['unit']}'
      ];

  Future<ProviderContainer> ready(List<Ingredient> ingredients) async {
    for (final h in ['h1', 'h2']) {
      await col(h, 'meal_plans').doc('2026-10-12').set({
        'days': {
          'Mandag': {
            'dinner': {'recipeId': 'a'}
          }
        }
      });
    }
    final c = ProviderContainer(overrides: [
      householdProvider.overrideWith((ref) => household),
      mealPlanProvider.overrideWith(() => MealPlanNotifier(firestore: fs)),
      groceryListProvider
          .overrideWith(() => GroceryListNotifier(firestore: fs)),
      recipesProvider.overrideWith(() => _Recipes(ingredients)),
      clockProvider.overrideWithValue(() => now),
    ]);
    addTearDown(c.dispose);
    await c.read(recipesProvider.future);
    await c.read(mealPlanProvider.future);
    await c.read(groceryListProvider.future);
    return c;
  }

  Future<({int added, int updated})?> run(ProviderContainer c) async {
    final t = c.read(mealPlanProvider.notifier).transferToShoppingList()!;
    final counts = await t.placed;
    await t.saved;
    return counts;
  }

  setUp(() {
    fs = FakeFirebaseFirestore();
    household = _Household();
  });

  test('efter skift af husstand lægges der sammen på den nye liste', () async {
    await seedLine('h1', 'x', 'Oksekød', '100');
    await seedLine('h2', 'y', ' OKSEKØD ', '1,5', 'G');
    final c = await ready([_ing('Oksekød', 200, 'g')]);

    household.move('h2');
    await c.read(mealPlanProvider.future);

    expect(await run(c), (added: 0, updated: 1));
    expect(await lines('h2'), [' OKSEKØD |201,5|G']);
    expect(await lines('h1'), ['Oksekød|100|g']);
  });

  test('mens listen genindlæses, kommer der ikke dubletter', () async {
    await seedLine('h1', 'x', 'Oksekød', '100');
    final c = await ready([_ing('Oksekød', 200, 'g')]);

    c.invalidate(groceryListProvider);

    expect(await run(c), (added: 0, updated: 1));
    expect(await lines('h1'), ['Oksekød|300|g']);
  });

  test('en vare tilføjet samtidig med overførslen bliver til samme linje',
      () async {
    final c = await ready([_ing('Oksekød', 200, 'g')]);

    await Future.wait([
      run(c),
      c.read(groceryListProvider.notifier).addItem(GroceryItem(
            id: 'q',
            name: 'oksekød',
            category: 'Kød',
            quantity: '50',
            unit: 'g',
            source: 'manual',
            createdAt: now,
          )),
    ]);

    expect(await lines('h1'), ['Oksekød|250|g']);
  });

  test('tekstmængder får egen linje, og manglende enhed er lig tom enhed',
      () async {
    await seedLine('h1', 's', 'Salt', 'lidt', null);
    await seedLine('h1', 'm', 'MEL', '2', null);
    final c = await ready([_ing('Salt', 1, ''), _ing('Mel', 1, '')]);

    expect(await run(c), (added: 1, updated: 1));
    expect(await lines('h1'),
        unorderedEquals(['Salt|lidt|null', 'MEL|3|null', 'Salt|1|']));
  });
}
