// "Gentag automatisk" i "Tilføj vare" (#34): varen på listen nu og den næste
// gang en periode senere – testet mod en falsk Firestore.

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skafferiet/core/models/recurrence.dart';
import 'package:skafferiet/core/models/recurring_item.dart';
import 'package:skafferiet/features/grocery/recurring/recurring_items_repository.dart';
import 'package:skafferiet/features/grocery/recurring/recurring_items_service.dart';

const _draft = RecurringItemDraft(
  name: 'Mælk',
  quantity: '2',
  unit: 'l',
  category: 'Mejeri',
  recurrence: WeeklyRecurrence(1),
);

void main() {
  late FakeFirebaseFirestore fs;
  late FirestoreRecurringItemsRepository repo;
  late RecurringItemsService service;
  // Onsdag 7. oktober 2026 kl. 10. Indkøbsdagen er lørdag.
  late DateTime now;

  setUp(() {
    fs = FakeFirebaseFirestore();
    now = DateTime(2026, 10, 7, 10);
    repo = FirestoreRecurringItemsRepository(firestore: fs);
    service = RecurringItemsService(repo, now: () => now);
  });

  Future<Map<String, Map<String, dynamic>>> docs(String collection) async {
    final snap = await fs.collection('households/h1/$collection').get();
    return {for (final d in snap.docs) d.id: d.data()};
  }

  Future<DateTime> addMilk() => service.createAndAddNow('h1', _draft,
      shoppingWeekday: DateTime.saturday, createdBy: 'uid');

  Future<List<RecurringItem>> recurring() async => [
        for (final e in (await docs('recurring_items')).entries)
          RecurringItem.fromMap(e.value, e.key)!,
      ];

  /// Kører den automatiske tilføjelse på dagen [day] i oktober – både via
  /// `processDue` og direkte, så transaktionen også prøves før forfald.
  Future<void> runOn(int day) async {
    now = DateTime(2026, 10, day, 12);
    final items = await recurring();
    await service.processDue('h1', items);
    for (final item in items) {
      await repo.processOccurrence('h1', item.id,
          today: DateTime(2026, 10, day), now: now);
    }
  }

  test('opretter fast vare, vare på listen og historik i samme omgang',
      () async {
    final next = await addMilk();
    expect(next, DateTime(2026, 10, 17));

    final item = (await docs('recurring_items')).entries.single;
    final grocery = (await docs('grocery_list')).entries.single;
    expect(grocery.key, 'rec_${item.key}_2026-10-10');
    expect(grocery.value['name'], 'Mælk');
    expect(grocery.value['quantity'], '2');
    expect(grocery.value['unit'], 'l');
    expect(grocery.value['category'], 'Mejeri');
    expect(grocery.value['isChecked'], false);
    expect(grocery.value['source'], 'recurring');
    expect(grocery.value['recurringId'], item.key);
    expect(item.value['lastGroceryItemId'], grocery.key);
    expect(item.value['nextDate'], '2026-10-17');
    expect(item.value['createdBy'], 'uid');

    final history = (await docs('item_history'))['mælk']!;
    expect(history['name'], 'Mælk');
    expect(history['useCount'], 1);
  });

  test('intet nyt før næste periode, og så præcis én når den forrige er købt',
      () async {
    await addMilk();
    final firstId = (await docs('grocery_list')).keys.single;
    await fs
        .doc('households/h1/grocery_list/$firstId')
        .update({'isChecked': true});

    for (var day = 7; day <= 15; day++) {
      await runOn(day);
      expect((await docs('grocery_list')).keys, [firstId], reason: '$day.');
    }

    await runOn(16);
    final id = (await recurring()).single.id;
    expect((await docs('grocery_list')).keys,
        unorderedEquals([firstId, 'rec_${id}_2026-10-17']));
    await runOn(16);
    expect(await docs('grocery_list'), hasLength(2));
  });

  test('står den forrige stadig ukrydset, tilføjes der ikke en ny', () async {
    await addMilk();
    final firstId = (await docs('grocery_list')).keys.single;

    for (var day = 7; day <= 16; day++) {
      await runOn(day);
    }

    expect((await docs('grocery_list')).keys, [firstId]);
    expect((await recurring()).single.nextDate, DateTime(2026, 10, 24));
  });

  test('en ens manuel vare og andre faste varer røres ikke', () async {
    const manual = {'name': 'Mælk', 'quantity': '1', 'source': 'manual'};
    await fs.doc('households/h1/grocery_list/manual').set(manual);
    await service.create('h1', _draft,
        shoppingWeekday: DateTime.saturday, createdBy: 'other');
    final before = (await docs('recurring_items')).entries.single;

    await addMilk();

    final groceries = await docs('grocery_list');
    expect(groceries, hasLength(2));
    expect(groceries['manual'], manual);
    final items = await docs('recurring_items');
    expect(items, hasLength(2));
    expect(items[before.key], before.value);
  });
}
