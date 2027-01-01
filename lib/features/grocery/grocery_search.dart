import '../../core/models/grocery_item.dart';
import '../../core/models/item_history.dart';
import '../../core/models/quick_add.dart';

// Kun et tal, evt. fulgt af én enhed: "2", "1,5", "2 l", "500g".
final _amountOnly = RegExp(r'^[\d.,]+\s*(\S*)$');

/// Det der søges efter på indkøbslisten, når [input] står i søg-og-tilføj-
/// feltet: varenavnet uden mængde og enhed, så "2 l mælk" søger på "mælk".
/// Er der kun skrevet en mængde endnu ("2 l"), er søgningen tom, så listen
/// ikke forsvinder, mens man er på vej til navnet.
String grocerySearchQuery(String input) {
  final name = parseQuickAdd(input).name;
  final unit = _amountOnly.firstMatch(name)?.group(1)?.toLowerCase();
  if (unit != null &&
      (unit.isEmpty || quickAddUnits.any((u) => u.toLowerCase() == unit))) {
    return '';
  }
  return normalizeItemQuery(name);
}

/// Varerne hvis navn indeholder [query] (fra [grocerySearchQuery]). Leder også
/// inde i ord, så "ost" finder "Flødeost". En tom søgning giver alle varer.
List<GroceryItem> searchGroceryItems(List<GroceryItem> items, String query) =>
    query.isEmpty
        ? items
        : items
            .where((i) => normalizeItemQuery(i.name).contains(query))
            .toList();

/// Står der en vare på listen, som brugeren nok mener med [query]? Så er der
/// ingen grund til at foreslå nye. Afkrydsede varer tæller ikke med (de er
/// købt), og det gør ord midt i et navn heller ikke: "mælk" skal stadig
/// foreslå "Mælk", selv om "Kokosmælk" står på listen.
bool isOnGroceryList(Iterable<GroceryItem> items, String query) =>
    query.isNotEmpty &&
    items.any((i) => !i.isChecked && matchesWordStart(i.name, query));

/// Står præcis [name] allerede uafkrydset på listen (uanset store/små
/// bogstaver og mellemrum)? Så skal den ikke tilføjes én gang til.
bool isExactlyOnGroceryList(Iterable<GroceryItem> items, String name) {
  final key = itemHistoryKey(name);
  return key != null &&
      items.any((i) => !i.isChecked && itemHistoryKey(i.name) == key);
}
