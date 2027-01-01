import 'dart:async';
import 'dart:developer' as developer;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/grocery_item.dart';
import '../../core/models/item_history.dart';
import '../../core/services/item_history_writer.dart';
import '../profile/household_provider.dart';

class GroceryListNotifier extends StreamNotifier<List<GroceryItem>> {
  final FirebaseFirestore _firestore;

  GroceryListNotifier({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  @override
  Stream<List<GroceryItem>> build() {
    final household = ref.watch(householdProvider);
    final householdId = household.householdId;

    // Husstanden er ikke hentet endnu: bliv ved med at vise "henter", ikke "tom".
    if (householdId == null) return const Stream.empty();

    return _firestore
        .collection('households')
        .doc(householdId)
        .collection('grocery_list')
        .snapshots()
        .map((snapshot) {
      final items = snapshot.docs
          .map((doc) => GroceryItem.fromMap(doc.data(), doc.id))
          .toList();
      items.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
      return items;
    });
  }

  Future<void> toggleItem(String id) async {
    final householdId = ref.read(householdProvider).householdId;
    if (householdId == null) return;

    final itemDoc = _firestore
        .collection('households')
        .doc(householdId)
        .collection('grocery_list')
        .doc(id);

    final doc = await itemDoc.get();
    if (doc.exists) {
      final current = doc.data()?['isChecked'] ?? false;
      await itemDoc.update({'isChecked': !current});
    }
  }

  Future<void> removeItem(String id) async {
    final householdId = ref.read(householdProvider).householdId;
    if (householdId == null) return;

    await _firestore
        .collection('households')
        .doc(householdId)
        .collection('grocery_list')
        .doc(id)
        .delete();
  }

  /// Lægger varen på listen og noterer den i varehistorikken i samme batch.
  Future<void> addItem(GroceryItem item) async {
    final householdId = ref.read(householdProvider).householdId;
    if (householdId == null) return;
    await _addAt(householdId, _newDoc(householdId), item);
  }

  /// Som [addItem], men giver også en `undo`, der tager varen af listen igen og
  /// ruller brugen i historikken tilbage. Var varen ikke [known] i historikken,
  /// fjernes den helt derfra, så en tastefejl ikke bliver foreslået senere.
  ({Future<void> saved, Future<void> Function() undo}) addItemWithUndo(
    GroceryItem item, {
    required bool known,
  }) {
    final householdId = ref.read(householdProvider).householdId;
    if (householdId == null) {
      return (saved: Future<void>.value(), undo: () async {});
    }
    final doc = _newDoc(householdId);
    return (
      saved: _addAt(householdId, doc, item),
      undo: () async {
        final key = itemHistoryKey(item.name);
        if (key != null) {
          final entry = ItemHistoryWriter.ref(_firestore, householdId, key);
          // For sig: er posten fjernet imens, skal varen stadig af listen.
          unawaited((known
                  ? entry.update({'useCount': FieldValue.increment(-1)})
                  : entry.delete())
              .catchError((Object e) {
            developer.log('Kunne ikke rulle historikken tilbage',
                error: e, name: 'item_history');
          }));
        }
        await doc.delete();
      },
    );
  }

  DocumentReference<Map<String, dynamic>> _newDoc(String householdId) =>
      _firestore
          .collection('households')
          .doc(householdId)
          .collection('grocery_list')
          .doc();

  Future<void> _addAt(String householdId,
      DocumentReference<Map<String, dynamic>> doc, GroceryItem item) async {
    final batch = _firestore.batch();
    batch.set(doc, item.toMap());
    ItemHistoryWriter.addToBatch(
      batch,
      _firestore,
      householdId,
      name: item.name,
      category: item.category,
      unit: item.unit,
      quantity: item.quantity,
    );
    await batch.commit();
  }

  Future<void> updateQuantity(String id, String newQuantity) async {
    final householdId = ref.read(householdProvider).householdId;
    if (householdId == null) return;

    await _firestore
        .collection('households')
        .doc(householdId)
        .collection('grocery_list')
        .doc(id)
        .update({'quantity': newQuantity});
  }

  /// Opdaterer kun de felter, brugeren kan redigere. Felter som `isChecked`
  /// og `sortOrder` røres ikke, så samtidige ændringer fra andre i
  /// husstanden ikke overskrives.
  Future<void> updateItem(
    String id, {
    required String name,
    required String quantity,
    required String? unit,
    required String category,
  }) async {
    final householdId = ref.read(householdProvider).householdId;
    if (householdId == null) return;

    final batch = _firestore.batch();
    batch.update(
      _firestore
          .collection('households')
          .doc(householdId)
          .collection('grocery_list')
          .doc(id),
      {
        'name': name,
        'quantity': quantity,
        'unit': unit,
        'category': category,
      },
    );
    ItemHistoryWriter.addToBatch(
      batch,
      _firestore,
      householdId,
      name: name,
      category: category,
      unit: unit,
      quantity: quantity,
    );
    await batch.commit();
  }

  Future<void> clearCheckedItems() async {
    final householdId = ref.read(householdProvider).householdId;
    if (householdId == null || state.value == null) return;

    final batch = _firestore.batch();
    final checkedItems = state.value!.where((item) => item.isChecked);

    if (checkedItems.isEmpty) return;

    for (final item in checkedItems) {
      final docRef = _firestore
          .collection('households')
          .doc(householdId)
          .collection('grocery_list')
          .doc(item.id);
      batch.delete(docRef);
    }

    await batch.commit();
  }

  Future<void> reorderItems(List<String> orderedIds) async {
    final householdId = ref.read(householdProvider).householdId;
    if (householdId == null) return;

    final batch = _firestore.batch();
    for (int i = 0; i < orderedIds.length; i++) {
      final docRef = _firestore
          .collection('households')
          .doc(householdId)
          .collection('grocery_list')
          .doc(orderedIds[i]);
      batch.update(docRef, {'sortOrder': i});
    }
    await batch.commit();
  }

  Future<void> clearAllItems() async {
    final householdId = ref.read(householdProvider).householdId;
    if (householdId == null || state.value == null) return;

    final batch = _firestore.batch();

    for (final item in state.value!) {
      final docRef = _firestore
          .collection('households')
          .doc(householdId)
          .collection('grocery_list')
          .doc(item.id);
      batch.delete(docRef);
    }

    await batch.commit();
  }
}

final groceryListProvider =
    StreamNotifierProvider<GroceryListNotifier, List<GroceryItem>>(() {
  return GroceryListNotifier();
});
