// Standardvarerne (#74): kataloget selv, blandingen med husstandens historik og
// hurtig-tilføj oven på blandingen.
import 'package:flutter_test/flutter_test.dart';
import 'package:skafferiet/core/data/grocery_catalog.dart';
import 'package:skafferiet/core/models/item_history.dart';
import 'package:skafferiet/core/models/quick_add.dart';
import 'package:skafferiet/core/models/recipe_units.dart';
import 'package:skafferiet/features/grocery/grocery_defaults.dart';
import 'package:skafferiet/shared/utils/number_format.dart';

ItemHistoryEntry _h(String name,
        {String category = 'Andet',
        String? unit,
        String? quantity,
        int useCount = 1}) =>
    ItemHistoryEntry(
      key: itemHistoryKey(name)!,
      name: name,
      category: category,
      unit: unit,
      quantity: quantity,
      useCount: useCount,
    );

void main() {
  group('kataloget', () {
    test('har omkring 300 varer uden dubletter', () {
      expect(groceryCatalog.length, inInclusiveRange(280, 350));
      final keys = groceryCatalog.map((c) => itemHistoryKey(c.name)).toList();
      expect(keys.toSet(), hasLength(keys.length));
    });

    test('hver vare har gyldigt navn, kategori, enhed og mængde', () {
      const units = {'stk', 'pk', 'bakke', 'kg', 'l', 'bdt', 'potte', 'dåse'};
      expect(
          units.difference({...defaultGroceryUnits, ...recipeUnits}), isEmpty);
      for (final c in groceryCatalog) {
        final r = c.name;
        expect(c.name, c.name.trim(), reason: r);
        expect(c.name.length, lessThanOrEqualTo(ItemHistoryLimits.maxName));
        expect(c.name, isNot(matches(RegExp(r'^\d|/'))), reason: r);
        expect(c.name[0], c.name[0].toUpperCase(), reason: r);
        expect(c.category.length,
            lessThanOrEqualTo(ItemHistoryLimits.maxCategory));
        expect(defaultGroceryCategories, contains(c.category), reason: r);
        expect(c.category, isNot('Andet'), reason: r);
        expect(units, contains(c.unit), reason: r);
        expect(c.quantity.length,
            lessThanOrEqualTo(ItemHistoryLimits.maxQuantity));
        expect(parseDanishNumber(c.quantity), greaterThan(0), reason: r);
      }
    });

    test('et tal foran en vare, man tæller, bliver til stk', () {
      for (final input in ['3 løg', '4 tomater', '2 rødvin', '6 boller']) {
        expect(resolveQuickAdd(input, catalogEntries)!.unit, 'stk',
            reason: input);
      }
    });

    test('dækker alle kategorier undtagen Andet', () {
      expect(groceryCatalog.map((c) => c.category).toSet(),
          defaultGroceryCategories.toSet()..remove('Andet'));
    });
  });

  group('blandingen', () {
    test('en ny husstand får Mælk · Mejeri · 1 l først på "mæ"', () {
      final first = suggestItems(blendWithCatalog(const []), 'mæ').first;
      expect((first.name, first.category, first.quantity, first.unit),
          ('Mælk', 'Mejeri', '1', 'l'));
      expect(first.fromCatalog, isTrue);
    });

    test('historik står altid før kataloget, også med useCount 0', () {
      final hits = suggestItems(
          blendWithCatalog([_h('Mælkesnitte', useCount: 0)]), 'mæ');
      expect(hits.first.name, 'Mælkesnitte');
      expect(hits.skip(1).every((e) => e.fromCatalog), isTrue);
      expect(hits.skip(1).first.name, 'Mælk');
    });

    test('samme nøgle: historikkens udgave bruges og står én gang', () {
      final all = blendWithCatalog([_h('  MÆLK ', category: 'Drikkevarer')]);
      final milk = all.where((e) => e.key == 'mælk').toList();
      expect(milk, hasLength(1));
      expect(milk.single.category, 'Drikkevarer');
      expect(milk.single.fromCatalog, isFalse);
    });

    test('højst 5 forslag, historik først og kataloget fylder op', () {
      final hits =
          suggestItems(blendWithCatalog([_h('Kaffefløde'), _h('Kål')]), 'k');
      expect(hits, hasLength(ItemHistoryLimits.maxSuggestions));
      expect(hits.map((e) => e.fromCatalog), [false, false, true, true, true]);
    });

    test('egne kategorier kommer kun fra historikken', () {
      final all = blendWithCatalog([_h('Mælk', category: 'Baby')]);
      expect(all.firstWhere((e) => e.key == 'mælk').category, 'Baby');
      expect(customCategoriesFrom(all, defaultGroceryCategories), ['Baby']);
    });
  });

  group('hurtig-tilføj oven på blandingen', () {
    final known = blendWithCatalog(const []);

    test('en katalogvare får kategori og enhed, men er ikke "kendt"', () {
      expect(resolveQuickAdd('2 mælk', known), (
        name: 'Mælk',
        known: false,
        category: 'Mejeri',
        quantity: '2',
        unit: 'l'
      ));
    });

    test('et tryk på et katalogforslag er heller ikke "kendt"', () {
      final milk = suggestItems(known, 'mæ').first;
      expect(quickAddFromHistory(milk).known, isFalse);
    });

    test('en vare fra historikken er "kendt" og vinder', () {
      final item = resolveQuickAdd('mælk',
          blendWithCatalog([_h('Mælk', category: 'Drikkevarer', unit: 'pk')]))!;
      expect(
          (item.known, item.category, item.unit), (true, 'Drikkevarer', 'pk'));
    });
  });
}
