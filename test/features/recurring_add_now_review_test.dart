// Review af #34: hvad der sker med en vare fra "Gentag automatisk", når den
// flyttes til Køleskabet, slettes, eller når indkøbsdagen skiftes bagefter.

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skafferiet/core/models/grocery_item.dart';
import 'package:skafferiet/core/models/recurrence.dart';
import 'package:skafferiet/core/models/recurring_item.dart';
import 'package:skafferiet/features/grocery/recurring/recurring_items_repository.dart';
import 'package:skafferiet/features/grocery/recurring/recurring_items_service.dart';
import 'package:skafferiet/features/pantry/pantry_transfer.dart';

const _draft = RecurringItemDraft(
  name: 'Mælk',
  quantity: '2',
  unit: 'l',
  category: 'Mejeri',
  recurrence: WeeklyRecurrence(1),
);

void main() {
  late FakeFirebaseFirestore fs;
  late RecurringItemsService service;
  // Onsdag 7. oktober 2026. Indkøbsdagen er lørdag.
  late DateTime now;

  setUp(() async {
    fs = FakeFirebaseFirestore();
    now = DateTime(2026, 10, 7, 10);
    service = RecurringItemsService(
        FirestoreRecurringItemsRepository(firestore: fs),
        now: () => now);
    await fs.doc('households/h1').set({'shoppingWeekday': DateTime.saturday});
    await service.createAndAddNow('h1', _draft,
        shoppingWeekday: DateTime.saturday, createdBy: 'uid');
  });

  Future<List<GroceryItem>> groceries() async => [
        for (final d
            in (await fs.collection('households/h1/grocery_list').get()).docs)
          GroceryItem.fromMap(d.data(), d.id),
      ];

  Future<RecurringItem> recurring() async {
    final d = (await fs.collection('households/h1/recurring_items').get()).docs;
    return RecurringItem.fromMap(d.single.data(), d.single.id)!;
  }

  Future<void> check() async => fs
      .doc('households/h1/grocery_list/${(await groceries()).single.id}')
      .update({'isChecked': true});

  Future<void> openAppOn(int day) async {
    now = DateTime(2026, 10, day, 12);
    await service.processDue('h1', [await recurring()]);
  }

  test('flyttet til Køleskabet: kommer først igen næste periode', () async {
    await check();
    await PantryTransfer(firestore: fs).move('h1', await groceries());
    expect(await groceries(), isEmpty);

    for (var day = 7; day <= 15; day++) {
      await openAppOn(day);
      expect(await groceries(), isEmpty, reason: 'den $day.');
    }
    await openAppOn(16);
    expect((await groceries()).single.id,
        (await recurring()).groceryItemIdFor(DateTime(2026, 10, 17)));
  });

  test('fortrudt flytning beholder koblingen til den faste vare', () async {
    await check();
    final before = (await groceries()).single;
    final transfer = PantryTransfer(firestore: fs);
    await transfer.undo('h1', await transfer.move('h1', [before]));

    final restored = (await groceries()).single;
    expect(restored.id, before.id);
    expect(restored.recurringId, (await recurring()).id);
    await openAppOn(16);
    expect(await groceries(), hasLength(2));
  });

  test('ny indkøbsdag bagefter: stadig først igen i den næste uge', () async {
    await check();
    await service
        .changeShoppingWeekday('h1', DateTime.thursday, [await recurring()]);
    expect((await recurring()).nextDate, DateTime(2026, 10, 15));
    for (var day = 7; day <= 13; day++) {
      await openAppOn(day);
    }
    expect(await groceries(), hasLength(1));
    await openAppOn(14);
    expect(await groceries(), hasLength(2));
  });

  test('stoppes den faste vare, bliver varen på listen stående', () async {
    await service.delete('h1', (await recurring()).id);
    expect((await groceries()).single.name, 'Mælk');
  });
}
