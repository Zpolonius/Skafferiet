import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../core/models/pantry_item.dart';
import '../../core/services/item_merge.dart';

/// Adgang til husstandens køleskab. Er et interface, så widgets kan testes
/// uden Firebase.
///
/// Skrivninger ses lokalt med det samme (også offline), men deres `Future`
/// bliver først færdig, når serveren har svaret. UI'et må derfor ikke vente på
/// dem – kun bruge dem til at vise en fejl.
abstract interface class PantryRepository {
  Stream<List<PantryItem>> watch(String householdId);

  /// Lægger varen i køleskabet, eller oveni en linje med samme navn og enhed
  /// (se [mergedQuantity]).
  Future<void> add(
    String householdId, {
    required String name,
    required String quantity,
    required String? unit,
    required String category,
  });

  /// Retter kun de felter brugeren har ændret (se [changedPantryFields]).
  Future<void> update(String householdId, PantryItem item, PantryItemEdit edit);

  Future<void> remove(String householdId, String id);

  /// Fortryd en fjernelse: varen kommer tilbage præcis som den var.
  Future<void> restore(String householdId, PantryItem item);
}

class FirestorePantryRepository implements PantryRepository {
  final FirebaseFirestore? _firestore;
  final DateTime Function() _now;

  FirestorePantryRepository({
    FirebaseFirestore? firestore,
    DateTime Function()? now,
  })  : _firestore = firestore,
        _now = now ?? DateTime.now;

  /// Tilføjelser læser listen, før de skriver. De startes én ad gangen, så den
  /// samme vare skrevet to gange hurtigt efter hinanden bliver til én linje.
  Future<void> _addQueue = Future.value();

  // Slås først op ved brug, så en skærm uden Firebase (fx i tests) ikke fejler
  // ved oprettelsen.
  CollectionReference<Map<String, dynamic>> _col(String householdId) =>
      (_firestore ?? FirebaseFirestore.instance)
          .collection('households')
          .doc(householdId)
          .collection('pantry_items');

  List<PantryItem> _items(QuerySnapshot<Map<String, dynamic>> snap) => [
        for (final d in snap.docs)
          if (PantryItem.fromMap(d.id, d.data()) case final item?) item,
      ];

  @override
  Stream<List<PantryItem>> watch(String householdId) =>
      _col(householdId).snapshots().map(_items);

  @override
  Future<void> add(
    String householdId, {
    required String name,
    required String quantity,
    required String? unit,
    required String category,
  }) {
    final done = Completer<void>();
    _addQueue = _addQueue.then((_) async {
      try {
        // Den lokale cache: svarer straks, virker offline og har ens egne
        // ventende skrivninger med. Tilføjer to telefoner den samme vare i
        // samme øjeblik, vinder den sidste – som på indkøbslisten.
        final existing = _items(
            await _col(householdId).get(const GetOptions(source: Source.cache)))
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
        final now = _now();
        for (final item in existing) {
          final merged = mergedQuantity(
            (name: item.name, quantity: item.quantity, unit: item.unit),
            (name: name, quantity: quantity, unit: unit),
          );
          if (merged == null) continue;
          done.complete(_col(householdId).doc(item.id).update({
            'quantity': merged,
            'updatedAt': now.millisecondsSinceEpoch,
          }));
          return;
        }
        final ref = _col(householdId).doc();
        done.complete(ref.set(PantryItem(
          id: ref.id,
          name: name,
          quantity: quantity,
          unit: unit,
          category: category,
          createdAt: now,
          updatedAt: now,
        ).toMap()));
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  @override
  Future<void> update(
      String householdId, PantryItem item, PantryItemEdit edit) async {
    final changes = changedPantryFields(item, edit);
    if (changes.isEmpty) return;
    await _col(householdId).doc(item.id).update({
      ...changes,
      'updatedAt': _now().millisecondsSinceEpoch,
    });
  }

  @override
  Future<void> remove(String householdId, String id) =>
      _col(householdId).doc(id).delete();

  @override
  Future<void> restore(String householdId, PantryItem item) =>
      _col(householdId).doc(item.id).set(item.toMap());
}
