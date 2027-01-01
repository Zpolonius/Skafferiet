import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/grocery_item.dart';
import '../../core/models/item_history.dart';
import '../../core/models/pantry_item.dart';
import '../../core/services/item_merge.dart';
import '../../shared/utils/number_format.dart';
import '../grocery/grocery_defaults.dart';

/// Hvad en flytning har gjort ved én linje i Køleskabet.
class PantryLineChange {
  final String id;
  final String? unit;

  /// Mængden før flytningen; `null` når linjen blev oprettet.
  final String? before;

  /// Mængden flytningen lagde på linjen.
  final String added;

  const PantryLineChange({
    required this.id,
    required this.unit,
    required this.before,
    required this.added,
  });
}

/// En gennemført flytning: nok til at vise hvad der skete og til at fortryde.
class PantryMove {
  /// Varerne som de stod på indkøbslisten, efter dokument-id.
  final Map<String, Map<String, dynamic>> groceries;
  final List<PantryLineChange> lines;

  /// Antal madvarer flyttet til Køleskabet.
  final int moved;

  /// Antal varer der kun er fjernet fra listen ([nonFoodGroceryCategory]).
  final int removed;

  const PantryMove({
    required this.groceries,
    required this.lines,
    required this.moved,
    required this.removed,
  });
}

/// En linje i Køleskabet, mens flytningen regnes ud.
class _Line {
  final DocumentReference<Map<String, dynamic>> ref;
  final String name;
  final String? unit;
  final String category;
  final String? before;
  String quantity;
  String? added;

  _Line({
    required this.ref,
    required this.name,
    required this.unit,
    required this.category,
    required this.before,
    required this.quantity,
    this.added,
  });
}

/// Flytter afkrydsede varer fra indkøbslisten til Køleskabet.
///
/// Det sker i en transaktion, der læser varerne igen: trykker to telefoner
/// samtidig, finder den sidste varerne væk, så intet tælles to gange. En
/// transaktion kræver forbindelse – uden den fejler kaldet, og intet er ændret.
class PantryTransfer {
  final FirebaseFirestore? _override;
  final DateTime Function() _now;

  PantryTransfer({FirebaseFirestore? firestore, DateTime Function()? now})
      : _override = firestore,
        _now = now ?? DateTime.now;

  FirebaseFirestore get _firestore => _override ?? FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> _col(
          String householdId, String name) =>
      _firestore.collection('households').doc(householdId).collection(name);

  Future<PantryMove> move(
      String householdId, Iterable<GroceryItem> checked) async {
    final pantry = _col(householdId, 'pantry_items');
    final groceries = _col(householdId, 'grocery_list');

    // En transaktion kan kun læse dokumenter, ikke søge. Find derfor først de
    // linjer, varerne måske kan lægges oveni; mængderne læses igen nedenfor.
    final keys = {for (final item in checked) itemHistoryKey(item.name)};
    final candidates = [
      for (final d in (await pantry.get()).docs)
        if (PantryItem.fromMap(d.id, d.data()) case final item?
            when keys.contains(itemHistoryKey(item.name)))
          item,
    ]..sort((a, b) => a.createdAt.compareTo(b.createdAt));

    return _firestore.runTransaction((tx) async {
      final taken = <String, Map<String, dynamic>>{};
      for (final item in checked) {
        final snap = await tx.get(groceries.doc(item.id));
        final data = snap.data();
        // Flyttet, slettet eller krydset fra af en anden imens.
        if (data == null || data['isChecked'] != true) continue;
        taken[item.id] = data;
      }
      final lines = <_Line>[];
      for (final candidate in candidates) {
        final snap = await tx.get(pantry.doc(candidate.id));
        final data = snap.data();
        final item = data == null ? null : PantryItem.fromMap(snap.id, data);
        if (item == null) continue;
        lines.add(_Line(
          ref: snap.reference,
          name: item.name,
          unit: item.unit,
          category: item.category,
          before: item.quantity,
          quantity: item.quantity,
        ));
      }

      var moved = 0;
      for (final MapEntry(key: id, value: data) in taken.entries) {
        final item = GroceryItem.fromMap(data, id);
        if (item.category == nonFoodGroceryCategory ||
            item.name.trim().isEmpty) {
          continue;
        }
        moved++;
        _place(lines, item, pantry);
      }

      final now = _now().millisecondsSinceEpoch;
      for (final line in lines) {
        if (line.added == null) continue;
        if (line.before == null) {
          tx.set(line.ref, {
            'name': line.name,
            'quantity': line.quantity,
            'unit': line.unit,
            'category': line.category,
            'createdAt': now,
            'updatedAt': now,
          });
        } else {
          tx.update(line.ref, {'quantity': line.quantity, 'updatedAt': now});
        }
      }
      for (final id in taken.keys) {
        tx.delete(groceries.doc(id));
      }

      return PantryMove(
        groceries: taken,
        lines: [
          for (final line in lines)
            if (line.added case final added?)
              PantryLineChange(
                id: line.ref.id,
                unit: line.unit,
                before: line.before,
                added: added,
              ),
        ],
        moved: moved,
        removed: taken.length - moved,
      );
    });
  }

  /// Lægger varen oveni en linje i [lines], eller tilføjer en ny.
  void _place(List<_Line> lines, GroceryItem item,
      CollectionReference<Map<String, dynamic>> pantry) {
    // Indkøbslistens felter er ikke begrænset af reglerne, men det er
    // Køleskabets. Én for lang tekst må ikke vælte hele flytningen.
    final name = _fit(item.name.trim(), PantryItemLimits.maxName);
    final rawUnit = item.unit?.trim() ?? '';
    final unit =
        rawUnit.isEmpty ? null : _fit(rawUnit, PantryItemLimits.maxUnit);
    final raw = item.quantity.trim();
    // "0" er ingen mængde, som på indkøbslisten.
    final quantity =
        raw.isEmpty ? '0' : _fit(raw, PantryItemLimits.maxQuantity);
    final entry = (name: name, quantity: quantity, unit: unit);

    for (final line in lines) {
      final sum = mergedQuantity(
          (name: line.name, quantity: line.quantity, unit: line.unit), entry);
      if (sum == null) continue;
      line.quantity = sum;
      final added = line.added;
      line.added = added == null
          ? quantity
          : formatQuantity(
              parseDanishQuantity(added)! + parseDanishQuantity(quantity)!);
      return;
    }
    lines.add(_Line(
      ref: pantry.doc(),
      name: name,
      unit: unit,
      category: _fit(item.category, PantryItemLimits.maxCategory),
      before: null,
      quantity: quantity,
      added: quantity,
    ));
  }

  /// Lægger varerne tilbage på indkøbslisten og trækker det flyttede fra igen.
  /// Har nogen brugt af eller lagt til linjen imens, er det stadig kun den
  /// flyttede mængde, der trækkes fra.
  Future<void> undo(String householdId, PantryMove move) {
    final pantry = _col(householdId, 'pantry_items');
    final groceries = _col(householdId, 'grocery_list');

    return _firestore.runTransaction((tx) async {
      for (final id in move.groceries.keys) {
        // Allerede fortrudt (fx "Prøv igen" efter et svar der gik tabt).
        if ((await tx.get(groceries.doc(id))).exists) return;
      }
      final current = <PantryLineChange, PantryItem>{};
      for (final line in move.lines) {
        final snap = await tx.get(pantry.doc(line.id));
        final data = snap.data();
        final item = data == null ? null : PantryItem.fromMap(snap.id, data);
        if (item != null) current[line] = item;
      }

      move.groceries.forEach((id, data) => tx.set(groceries.doc(id), data));
      current.forEach((line, item) {
        final ref = pantry.doc(line.id);
        // Har en anden rettet enheden, passer mængden ikke længere.
        if (item.unit != line.unit) return;
        final now = parseDanishQuantity(item.quantity);
        final added = parseDanishQuantity(line.added);
        if (now == null || added == null) {
          if (line.before == null && item.quantity == line.added) {
            tx.delete(ref);
          }
          return;
        }
        final left = now - added;
        // Under en tusindedel er afrunding, ikke en rest.
        final isEmpty = left < 0.0005;
        final wasZero = line.before != null &&
            parseDanishQuantity(line.before!) == 0 &&
            left > -0.0005;
        if (isEmpty && !wasZero) {
          tx.delete(ref);
        } else {
          tx.update(ref, {
            'quantity': formatQuantity(isEmpty ? 0 : left),
            'updatedAt': _now().millisecondsSinceEpoch,
          });
        }
      });
    });
  }

  /// [text] forkortet til [max] uden at dele et tegn som en emoji midt over.
  static String _fit(String text, int max) {
    if (text.length <= max) return text;
    final runes = StringBuffer();
    for (final rune in text.runes) {
      final char = String.fromCharCode(rune);
      if (runes.length + char.length > max) break;
      runes.write(char);
    }
    return runes.toString();
  }
}

final pantryTransferProvider =
    Provider<PantryTransfer>((ref) => PantryTransfer());
