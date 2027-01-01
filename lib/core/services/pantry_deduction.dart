/// Ren regnelogik for at trække en rets ingredienser fra Køleskabet (#83).
/// Ingen Firebase og intet ur, så alt kan testes direkte.
library;

import '../../shared/utils/number_format.dart';
import '../models/item_history.dart';
import '../models/pantry_item.dart';
import '../models/recipe.dart';
import '../models/recipe_units.dart';

/// Under en tusindedel er afrunding, ikke en rest.
const _epsilon = 0.0005;

/// Hvad en enhed måler ([kind]), og faktoren til grundenheden (g, ml eller
/// enheden selv). Kun samme [kind] kan trækkes fra hinanden. En vare uden enhed
/// tælles i stykker: "10 æg" i Køleskabet passer til "4 stk" i opskriften.
({String kind, double factor}) _measureOf(String? unit) {
  final u = canonicalUnit(unit ?? '').toLowerCase();
  final factor = toGramsOrMl(1, u);
  if (factor == null) return (kind: u.isEmpty ? 'stk' : u, factor: 1);
  return (kind: isVolumeUnit(u) ? 'ml' : 'g', factor: factor);
}

const _smallerUnit = {'l': 'dl', 'dl': 'ml', 'cl': 'ml', 'kg': 'g'};

/// [base] (g, ml eller antal) skrevet i [unit], eller i en mindre enhed når
/// der er under 1 tilbage: 800 ml i "l" er "8 dl". `null` hvis mængden er for
/// lang at gemme.
({String quantity, String? unit})? pantryAmount(double base, String? unit) {
  var result = unit;
  var value = base / _measureOf(unit).factor;
  while (value < 1 - _epsilon) {
    final smaller = _smallerUnit[canonicalUnit(result ?? '').toLowerCase()];
    if (smaller == null) break;
    result = smaller;
    value = base / _measureOf(smaller).factor;
  }
  // Så store tal skrives som "1e+21" og kan ikke læses igen.
  if (value >= 1e10) return null;
  for (final text in [
    formatQuantity(value),
    formatDanishNumber(value, maxDecimals: 0),
  ]) {
    if (text.length <= PantryItemLimits.maxQuantity) {
      return (quantity: text, unit: result);
    }
  }
  return null;
}

/// Hvad en ret har taget fra én linje i Køleskabet: nok til at lægge det
/// tilbage, også når linjen er slettet.
class PantryTake {
  final String id;
  final String name;

  /// Linjens enhed, før der blev taget af den.
  final String? unit;
  final String category;

  /// Mængden i g, ml eller antal.
  final double amount;

  const PantryTake({
    required this.id,
    required this.name,
    required this.unit,
    required this.category,
    required this.amount,
  });

  PantryTake withUnit(String? unit) => PantryTake(
      id: id, name: name, unit: unit, category: category, amount: amount);

  /// Fx "Mælk 2 dl".
  String get label {
    final shown = pantryAmount(amount, unit);
    return [name, shown?.quantity, shown?.unit].nonNulls.join(' ');
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'unit': unit,
        'category': category,
        'amount': amount,
      };

  static PantryTake? fromMap(Object? raw) {
    if (raw
        case {
          'id': final String id,
          'name': final String name,
          'category': final String category,
          'amount': final num amount,
        } when id.isNotEmpty && amount > 0) {
      final unit = raw['unit'];
      return PantryTake(
        id: id,
        name: name,
        unit: unit is String ? unit : null,
        category: category,
        amount: amount.toDouble(),
      );
    }
    return null;
  }
}

/// Resultatet af at trække én ret fra.
class PantryDeduction {
  /// Varerne bagefter; en linje, der er brugt op, er ikke med.
  final List<PantryItem> items;
  final List<PantryTake> takes;

  /// Varer der er i Køleskabet, men hvis mængde ikke kan sammenlignes med
  /// opskriftens (fx "2 fed" og "1 stk"). De er ikke rørt.
  final List<String> skipped;

  const PantryDeduction(this.items, this.takes, this.skipped);
}

/// Trækker [ingredients] fra [items]. Står en vare på flere linjer, bruges den
/// ældste først. Der trækkes aldrig mere fra, end der er.
///
/// Ingredienser uden mængde ("efter smag") og varer, hvor husstanden ikke har
/// angivet en mængde ("0"), springes over i stilhed: der er intet at regne på.
PantryDeduction deductIngredients(
    List<PantryItem> items, Iterable<Ingredient> ingredients) {
  final left = [...items]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  final takes = <String, PantryTake>{};
  final skipped = <String>{};

  for (final ingredient in ingredients) {
    final key = itemHistoryKey(ingredient.name);
    if (key == null || !(ingredient.quantity > 0)) continue;
    final wanted = _measureOf(ingredient.unit);
    var need = ingredient.quantity * wanted.factor;
    var matched = false;
    String? mismatch;

    for (final line in [...left]) {
      if (need < _epsilon) break;
      if (itemHistoryKey(line.name) != key) continue;
      final number = parseDanishQuantity(line.quantity);
      if (number == 0) continue;
      final measure = _measureOf(line.unit);
      if (number == null || measure.kind != wanted.kind) {
        mismatch = line.name;
        continue;
      }
      final have = number * measure.factor;
      final used = have < need ? have : need;
      final rest = have - used;
      final index = left.indexOf(line);
      if (rest < _epsilon) {
        left.removeAt(index);
      } else {
        final amount = pantryAmount(rest, line.unit);
        if (amount == null) {
          mismatch = line.name;
          continue;
        }
        left[index] = _withAmount(line, amount);
      }
      matched = true;
      need -= used;
      final earlier = takes[line.id];
      takes[line.id] = PantryTake(
        id: line.id,
        name: line.name,
        unit: earlier == null ? line.unit : earlier.unit,
        category: line.category,
        amount: used + (earlier?.amount ?? 0),
      );
    }
    if (!matched && mismatch != null) skipped.add(mismatch);
  }
  return PantryDeduction(left, takes.values.toList(), skipped.toList());
}

/// Linjen [current] med det, [take] tog, lagt tilbage. `null` hvis den ikke
/// længere er den samme vare i en enhed, der kan regnes med; så skal varen have
/// sin egen linje ([restoredItem]).
PantryItem? restoreTake(PantryItem current, PantryTake take) {
  if (itemHistoryKey(current.name) != itemHistoryKey(take.name)) return null;
  final measure = _measureOf(current.unit);
  final number = parseDanishQuantity(current.quantity);
  if (number == null || measure.kind != _measureOf(take.unit).kind) return null;
  final amount = pantryAmount(number * measure.factor + take.amount, take.unit);
  return amount == null ? null : _withAmount(current, amount);
}

/// En ny linje med præcis det, [take] tog.
PantryItem restoredItem(PantryTake take, String id, DateTime now) {
  // Kan ikke være for lang: mængden stod på en linje i forvejen.
  final amount =
      pantryAmount(take.amount, take.unit) ?? (quantity: '0', unit: take.unit);
  return PantryItem(
    id: id,
    name: take.name,
    quantity: amount.quantity,
    unit: amount.unit,
    category: take.category,
    createdAt: now,
    updatedAt: now,
  );
}

PantryItem _withAmount(
        PantryItem item, ({String quantity, String? unit}) amount) =>
    PantryItem(
      id: item.id,
      name: item.name,
      quantity: amount.quantity,
      unit: amount.unit,
      category: item.category,
      createdAt: item.createdAt,
      updatedAt: item.updatedAt,
    );
