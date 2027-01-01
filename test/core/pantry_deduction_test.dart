import 'package:flutter_test/flutter_test.dart';
import 'package:skafferiet/core/models/pantry_item.dart';
import 'package:skafferiet/core/models/recipe.dart';
import 'package:skafferiet/core/services/pantry_deduction.dart';

PantryItem item(String id, String name, String quantity, String? unit,
        {int created = 1}) =>
    PantryItem(
      id: id,
      name: name,
      quantity: quantity,
      unit: unit,
      category: 'Andet',
      createdAt: DateTime.fromMillisecondsSinceEpoch(created),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(created),
    );

Ingredient needs(String name, double quantity, String unit) =>
    Ingredient(name: name, quantity: quantity, unit: unit, category: 'Andet');

String show(PantryItem i) => [i.quantity, i.unit].nonNulls.join(' ');

void main() {
  /// Resten af én linje efter at have brugt [q] [unit]; "væk" når den er tom.
  String after(String have, String? haveUnit, double q, String unit) {
    final r = deductIngredients(
        [item('a', 'Vare', have, haveUnit)], [needs('vare', q, unit)]);
    return r.items.isEmpty ? 'væk' : show(r.items.single);
  }

  test('omregner mellem rumfang og mellem vægt', () {
    expect(after('1', 'l', 2, 'dl'), '8 dl');
    expect(after('2', 'l', 5, 'dl'), '1,5 l');
    expect(after('1', 'kg', 400, 'g'), '600 g');
    expect(after('1,5', 'kg', 400, 'g'), '1,1 kg');
    expect(after('1', 'dl', 2, 'spsk'), '70 ml');
    expect(after('1.000', 'g', 0.25, 'kg'), '750 g');
    expect(after('5', 'DL', 1, 'dl'), '4 DL');
  });

  test('samme enhed, stk og ingen enhed', () {
    expect(after('4', 'fed', 2, 'fed'), '2 fed');
    expect(after('10', null, 4, 'stk'), '6');
    expect(after('10', 'stk', 4, ''), '6 stk');
  });

  test('brugt op eller for lidt: varen er væk, aldrig minus', () {
    expect(after('2', 'dl', 2, 'dl'), 'væk');
    expect(after('1', 'dl', 1, 'l'), 'væk');
    final r = deductIngredients(
        [item('a', 'Mælk', '1', 'dl')], [needs('Mælk', 1, 'l')]);
    expect(r.takes.single.amount, 100, reason: 'kun det der var');
  });

  test('enheder der ikke passer sammen, røres ikke og nævnes', () {
    for (final (have, unit, need) in [
      ('1', 'stk', 'fed'),
      ('1', 'l', 'g'),
      ('en rest', null, 'stk'),
    ]) {
      final r = deductIngredients(
          [item('a', 'Hvidløg', have, unit)], [needs('hvidløg', 2, need)]);
      expect(r.items.single.quantity, have);
      expect(r.takes, isEmpty);
      expect(r.skipped, ['Hvidløg']);
    }
  });

  test('uden mængde eller ikke hjemme: springes over i stilhed', () {
    final r = deductIngredients([
      item('a', 'Salt', '1', 'kg'),
      item('b', 'Peber', '0', null),
    ], [
      needs('Salt', 0, ''),
      needs('Peber', 1, 'tsk'),
      needs('Smør', 50, 'g'),
    ]);
    expect(r.items, hasLength(2));
    expect(r.takes, isEmpty);
    expect(r.skipped, isEmpty);
  });

  test('flere linjer: ældste først, og resten fra den næste', () {
    final r = deductIngredients([
      item('ny', 'Mælk', '1', 'l', created: 2),
      item('pk', 'Mælk', '1', 'pk', created: 0),
      item('gl', 'mælk', '2', 'dl', created: 1),
    ], [
      needs('Mælk', 5, 'dl')
    ]);
    expect(
        {for (final i in r.items) i.id: show(i)}, {'pk': '1 pk', 'ny': '7 dl'});
    expect(r.takes.map((t) => t.label), ['mælk 2 dl', 'Mælk 3 dl']);
    expect(r.skipped, isEmpty);
  });

  test('samme vare to gange i en ret bliver til ét fradrag', () {
    final r = deductIngredients([item('a', 'Mælk', '1', 'l')],
        [needs('Mælk', 2, 'dl'), needs('Mælk', 3, 'dl')]);
    expect(show(r.items.single), '5 dl');
    expect(r.takes.single.label, 'Mælk 5 dl');
    expect(show(restoreTake(r.items.single, r.takes.single)!), '1 l');
  });

  test('en mængde, der ikke kan gemmes, lader linjen være', () {
    expect(after('1e300', null, 1, 'stk'), '1e300');
    expect(pantryAmount(1234567.123, 'g')!.quantity, '1234567');
  });

  test('tilbagelægning kræver samme vare og en enhed der passer', () {
    const take = PantryTake(
        id: 'a', name: 'Mælk', unit: 'l', category: 'Andet', amount: 200);
    expect(show(restoreTake(item('a', 'Mælk', '8', 'dl'), take)!), '1 l');
    expect(show(restoreTake(item('a', 'Mælk', '3', 'l'), take)!), '3,2 l');
    expect(restoreTake(item('a', 'Smør', '8', 'dl'), take), isNull);
    expect(restoreTake(item('a', 'Mælk', '8', 'stk'), take), isNull);
    expect(show(restoredItem(take, 'x', DateTime(2027))), '2 dl');
  });
}
