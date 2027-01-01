import 'dart:async';
import 'dart:developer' as developer;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/grocery_item.dart';
import '../../core/models/item_history.dart';
import '../../core/services/firestore_errors.dart';
import '../../core/services/item_history_writer.dart';
import '../profile/household_provider.dart';
import 'grocery_merge.dart';

class GroceryListNotifier extends StreamNotifier<List<GroceryItem>> {
  final FirebaseFirestore _firestore;

  /// Hvor længe [addItemsCounted] venter på serveren, før den lokale kopi bruges.
  final Duration readTimeout;

  GroceryListNotifier(
      {FirebaseFirestore? firestore,
      this.readTimeout = const Duration(seconds: 5)})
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

  /// Lægger varen på listen, se [addItems].
  Future<void> addItem(GroceryItem item) => addItems([item]);

  /// Lægger varerne på listen og noterer dem i varehistorikken i samme batch.
  /// En vare, der allerede står på listen, lægges oveni linjen (se
  /// [mergedGroceryQuantity]). Bliver først færdig, når serveren har svaret.
  Future<void> addItems(List<GroceryItem> items) {
    final householdId = ref.read(householdProvider).householdId;
    if (householdId == null || items.isEmpty) return Future.value();
    return _add(householdId, items).saved;
  }

  /// Som [addItems], men fortæller også hvor mange linjer der er nye
  /// (`added`), og hvor mange der fik mere (`updated`). Er listen ikke hentet,
  /// læses den først, så ens varer stadig lægges sammen.
  ///
  /// `placed` bliver færdig, så snart varerne er skrevet lokalt (også offline),
  /// og er `null`, hvis det ikke nåede så langt. `saved` er serverens svar.
  ({Future<({int added, int updated})?> placed, Future<void> saved})
      addItemsCounted(List<GroceryItem> items) {
    final householdId = ref.read(householdProvider).householdId;
    if (householdId == null || items.isEmpty) {
      return (
        placed: Future.value((added: 0, updated: 0)),
        saved: Future.value(),
      );
    }
    final (:saved, :adding) = _add(householdId, items, readIfUnloaded: true);
    return (
      placed: adding.placed.then((p) =>
          p == null ? null : (added: adding.added, updated: adding.updated)),
      saved: saved,
    );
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
    final (:saved, :adding) = _add(householdId, [item]);
    return (
      saved: saved,
      undo: () async {
        if (adding.undone) return;
        adding.undone = true;
        // Ventet: historikken må ikke rulles tilbage, før den er skrevet.
        final placed = await adding.placed;
        // Blev varen afvist, er der hverken en linje eller historik at fortryde.
        if (placed == null || adding.failed) return;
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
        await _undoLine(placed.single, saved: adding.saved);
      },
    );
  }

  /// Tilføjelser læser listen, før de skriver. De startes én ad gangen, så den
  /// samme vare tilføjet to gange hurtigt efter hinanden bliver til én linje.
  Future<void> _queue = Future.value();

  /// Kører [task], når de forrige er færdige. [task] må ikke give en skrivnings
  /// `Future` direkte tilbage: offline bliver den aldrig færdig.
  Future<T> _queued<T>(Future<T> Function() task) {
    final result = _queue.then((_) => task());
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  CollectionReference<Map<String, dynamic>> _list(String householdId) =>
      _firestore
          .collection('households')
          .doc(householdId)
          .collection('grocery_list');

  ({Future<void> saved, _Adding adding}) _add(
      String householdId, List<GroceryItem> items,
      {bool readIfUnloaded = false}) {
    // Kun når listen er hentet; ellers kendes linjerne ikke.
    final loaded = state.hasValue && !state.isLoading && !state.hasError;
    final first = Completer<List<_Placed>?>();
    final adding = _Adding(first.future);

    Future<void> save() async {
      try {
        var write = await _queued(() => _write(householdId, items,
            loaded ? const GetOptions(source: Source.cache) : null,
            serverFirst: !loaded && readIfUnloaded));
        adding.added = write.added;
        adding.updated = write.updated;
        first.complete(write.placed);
        try {
          await write.ack;
        } catch (e) {
          // En linje, vi ville lægge oveni, er slettet imens (fx mens man var
          // offline). Så afvises hele batchen: læs fra serveren og prøv igen.
          if (!isFirestoreError(e, 'not-found')) rethrow;
          final retry = _queued(() async => adding.undone
              ? null
              : await _write(householdId, items, const GetOptions()));
          adding.placed =
              retry.then((w) => w?.placed, onError: (Object _) => null);
          final second = await retry;
          if (second == null) return;
          await second.ack;
        }
        adding.saved = true;
      } catch (_) {
        adding.failed = true;
        if (!first.isCompleted) first.complete(null);
        rethrow;
      }
    }

    return (saved: save(), adding: adding);
  }

  /// Læser listen på serveren, så der ikke lægges sammen ud fra en gammel
  /// kopi. Svarer den ikke, bruges den lokale kopi.
  Future<QuerySnapshot<Map<String, dynamic>>> _readServerFirst(
      CollectionReference<Map<String, dynamic>> list) async {
    try {
      return await list.get(const GetOptions()).timeout(readTimeout);
    } catch (e) {
      developer.log('Bruger den lokale liste', error: e, name: 'grocery');
      return list.get(const GetOptions(source: Source.cache));
    }
  }

  /// Skriver ét batch. [read] er hvordan de nuværende linjer læses, og
  /// [serverFirst] bruger [_readServerFirst] i stedet. Uden nogen af dem får
  /// hver vare en ny linje (dog samles ens varer i samme kald).
  Future<({List<_Placed> placed, int added, int updated, Future<void> ack})>
      _write(String householdId, List<GroceryItem> items, GetOptions? read,
          {bool serverFirst = false}) async {
    final list = _list(householdId);
    final lines = <_Line>[];
    if (read != null || serverFirst) {
      try {
        final snapshot =
            serverFirst ? await _readServerFirst(list) : await list.get(read);
        for (final d in snapshot.docs) {
          lines.add(_Line(d.reference, GroceryItem.fromMap(d.data(), d.id)));
        }
        lines.sort((a, b) => a.item.sortOrder.compareTo(b.item.sortOrder));
      } catch (e) {
        // Hellere en dublet end en vare der forsvinder.
        developer.log('Kunne ikke læse listen', error: e, name: 'grocery');
        lines.clear();
      }
    }

    final batch = _firestore.batch();
    final placed = <_Placed>[];
    for (final item in items) {
      _Line? target;
      String? sum;
      for (final line in lines) {
        sum = mergedGroceryQuantity(line.item, item);
        if (sum != null) {
          target = line;
          break;
        }
      }
      if (target == null) {
        target = _Line(list.doc(), item, isNew: true);
        lines.add(target);
        placed.add(_Placed(target.ref,
            written: item.quantity, added: item.quantity, unit: item.unit));
      } else {
        placed.add(_Placed(target.ref,
            before: target.item.quantity,
            written: sum!,
            added: item.quantity,
            unit: target.item.unit));
        target.item = target.item.copyWith(
            quantity: sum, imageUrl: target.item.imageUrl ?? item.imageUrl);
        target.changed = true;
      }
    }
    for (final line in lines) {
      if (line.isNew) {
        batch.set(line.ref, line.item.toMap());
      } else if (line.changed) {
        batch.update(line.ref, {
          'quantity': line.item.quantity,
          if (!line.hadImage && line.item.imageUrl != null)
            'imageUrl': line.item.imageUrl,
        });
      }
    }
    // Historikken til sidst, én skrivning pr. tilføjet vare.
    for (final item in items) {
      ItemHistoryWriter.addToBatch(
        batch,
        _firestore,
        householdId,
        name: item.name,
        category: item.category,
        unit: item.unit,
        quantity: item.quantity,
      );
    }
    // ignore(): fejlen hentes af den der venter på `ack` bagefter.
    return (
      placed: placed,
      added: lines.where((l) => l.isNew).length,
      updated: lines.where((l) => !l.isNew && l.changed).length,
      ack: batch.commit()..ignore(),
    );
  }

  /// Tager det tilføjede af linjen igen. [saved] er om serveren har bekræftet
  /// tilføjelsen; ellers (fx offline) bruges den lokale kopi og en almindelig
  /// skrivning, som lægges i kø efter tilføjelsen.
  Future<void> _undoLine(_Placed placed, {required bool saved}) async {
    GroceryUndo plan(Map<String, dynamic>? data) {
      // Væk, eller enheden er rettet: så røres linjen ikke.
      if (data == null || data['unit'] != placed.unit) return const LeaveLine();
      return groceryUndo(
        current: '${data['quantity'] ?? ''}',
        written: placed.written,
        before: placed.before,
        added: placed.added,
      );
    }

    Future<void> fromCache() async {
      final write = await _queued(() async {
        GroceryUndo undo;
        try {
          undo = plan((await placed.ref
                  .get(const GetOptions(source: Source.cache)))
              .data());
        } catch (_) {
          // Ukendt: en linje vi selv oprettede fjernes stadig.
          undo = placed.before == null ? const DeleteLine() : const LeaveLine();
        }
        final ack = switch (undo) {
          DeleteLine() => placed.ref.delete(),
          SetQuantity(:final quantity) =>
            placed.ref.update({'quantity': quantity}),
          LeaveLine() => Future<void>.value(),
        };
        return (ack: ack..ignore());
      });
      try {
        await write.ack;
      } catch (e) {
        if (!isFirestoreError(e, 'not-found')) rethrow;
      }
    }

    if (!saved) return fromCache();

    try {
      await _firestore.runTransaction((tx) async {
        switch (plan((await tx.get(placed.ref)).data())) {
          case DeleteLine():
            tx.delete(placed.ref);
          case SetQuantity(:final quantity):
            tx.update(placed.ref, {'quantity': quantity});
          case LeaveLine():
            break;
        }
      });
    } catch (e) {
      if (!isFirestoreError(e, 'unavailable') &&
          !isFirestoreError(e, 'deadline-exceeded')) {
        rethrow;
      }
      await fromCache();
    }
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

/// En linje, mens en tilføjelse planlægges.
class _Line {
  final DocumentReference<Map<String, dynamic>> ref;
  final bool isNew;
  final bool hadImage;
  GroceryItem item;
  bool changed = false;

  _Line(this.ref, this.item, {this.isNew = false})
      : hadImage = item.imageUrl != null;
}

/// Hvor en tilføjet vare havnede, så den kan fortrydes (se [groceryUndo]).
class _Placed {
  final DocumentReference<Map<String, dynamic>> ref;
  final String? before;
  final String written;
  final String added;
  final String? unit;

  _Placed(this.ref,
      {this.before,
      required this.written,
      required this.added,
      required this.unit});
}

/// En igangværende tilføjelse.
class _Adding {
  /// Linjerne, så snart skrivningen er sendt; `null` hvis det ikke nåede så
  /// langt. Udskiftes, hvis der må prøves igen.
  Future<List<_Placed>?> placed;

  /// Nye linjer og eksisterende linjer, der fik mere.
  int added = 0;
  int updated = 0;
  bool saved = false;
  bool failed = false;
  bool undone = false;

  _Adding(this.placed);
}

final groceryListProvider =
    StreamNotifierProvider<GroceryListNotifier, List<GroceryItem>>(() {
  return GroceryListNotifier();
});
