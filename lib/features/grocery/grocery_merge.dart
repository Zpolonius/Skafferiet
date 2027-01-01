import '../../core/models/grocery_item.dart';
import '../../core/services/item_merge.dart';
import '../../shared/utils/number_format.dart';

/// Den samlede mængde, når [added] lægges oveni linjen [line] på
/// indkøbslisten, eller `null` når varen skal have sin egen linje. Krydsede
/// linjer og faste varer slås aldrig sammen; resten står i [mergedQuantity].
String? mergedGroceryQuantity(GroceryItem line, GroceryItem added) {
  bool recurring(GroceryItem i) =>
      i.source == GroceryItem.sourceRecurring || i.recurringId != null;
  if (line.isChecked || recurring(line) || recurring(added)) return null;
  return mergedQuantity(
    (name: line.name, quantity: line.quantity, unit: line.unit),
    (name: added.name, quantity: added.quantity, unit: added.unit),
  );
}

/// Hvad "Fortryd" skal gøre ved linjen.
sealed class GroceryUndo {
  const GroceryUndo();
}

class LeaveLine extends GroceryUndo {
  const LeaveLine();
}

class DeleteLine extends GroceryUndo {
  const DeleteLine();
}

class SetQuantity extends GroceryUndo {
  final String quantity;
  const SetQuantity(this.quantity);
}

/// Fortryder en tilføjelse af [added] på en linje, hvor der nu står [current].
/// [written] er det tilføjelsen skrev, og [before] det der stod før (`null`
/// når tilføjelsen oprettede linjen). Står [written] der stadig, gendannes
/// linjen præcis; ellers trækkes kun det tilføjede fra.
GroceryUndo groceryUndo({
  required String current,
  required String written,
  required String? before,
  required String added,
}) {
  if (current == written) {
    return before == null ? const DeleteLine() : SetQuantity(before);
  }
  final now = parseDanishQuantity(current);
  final amount = parseDanishQuantity(added);
  if (now == null || amount == null) return const LeaveLine();
  final left = now - amount;
  // Under det halve af den mindste mængde [formatQuantity] kan vise.
  if (left < 0.0005) {
    return before == null ? const DeleteLine() : const LeaveLine();
  }
  return SetQuantity(formatQuantity(left));
}
