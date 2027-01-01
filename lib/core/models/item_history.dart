import 'package:cloud_firestore/cloud_firestore.dart';
import '../../features/grocery/grocery_defaults.dart';
import '../data/grocery_catalog.dart';

/// Grænser for en historikpost. Samme som for indkøbsvarer og faste varer, og
/// de skal holdes i trit med `firestore.rules` (`item_history`).
class ItemHistoryLimits {
  static const maxName = 80;
  static const maxCategory = 40;
  static const maxUnit = 20;
  static const maxQuantity = 10;

  /// Hvor mange af de senest brugte varer der hentes og søges i.
  static const maxEntries = 500;

  /// Hvor mange forslag der vises ad gangen.
  static const maxSuggestions = 5;
}

/// Historikkens nøgle for et varenavn: små bogstaver, trimmet og med enkelt
/// mellemrum (`Hakket  Oksekød ` -> `hakket oksekød`). Nøglen bruges som
/// Firestore-dokument-id, så den må hverken indeholde `/`, være `.`/`..` eller
/// ligne `__navn__`. Giver `null` for et tomt navn – så skrives der ingen
/// historik.
String? itemHistoryKey(String name) {
  var key = name.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
  if (key.isEmpty) return null;
  key = key.replaceAll(
      '/', '\u2215'); // ∕ (divisionsstreg) – '/' er ikke tilladt i et id
  if (key == '.' || key == '..' || RegExp(r'^__.*__$').hasMatch(key)) {
    key = '~$key';
  }
  return key;
}

/// Én vare husstanden tidligere har brugt, så den kan foreslås igen.
class ItemHistoryEntry {
  final String key;
  final String name;
  final String category;
  final String? unit;
  final String? quantity;
  final int useCount;
  final DateTime? lastUsed;

  /// True for en standardvare fra [groceryCatalog], som husstanden ikke selv
  /// har brugt. Findes ikke i Firestore.
  final bool fromCatalog;

  const ItemHistoryEntry({
    required this.key,
    required this.name,
    required this.category,
    this.unit,
    this.quantity,
    this.useCount = 1,
    this.lastUsed,
    this.fromCatalog = false,
  });

  /// `null` hvis dokumentet mangler navn (så ignoreres det).
  static ItemHistoryEntry? fromMap(String key, Map<String, dynamic> map) {
    final name = map['name'];
    if (name is! String || name.trim().isEmpty) return null;
    final category = normalizeGroceryCategory(map['category'] as String?);
    final unit = map['unit'];
    final quantity = map['quantity'];
    final lastUsed = map['lastUsed'];
    final useCount = map['useCount'];
    return ItemHistoryEntry(
      key: key,
      name: name,
      category: category,
      unit: unit is String && unit.isNotEmpty ? unit : null,
      quantity: quantity is String && quantity.isNotEmpty ? quantity : null,
      useCount: useCount is int ? useCount : 1,
      lastUsed: lastUsed is Timestamp ? lastUsed.toDate() : null,
    );
  }
}

/// Standardvarerne som forslag (bygges først, når de skal bruges).
final List<ItemHistoryEntry> catalogEntries = List.unmodifiable([
  for (final c in groceryCatalog)
    ItemHistoryEntry(
      key: itemHistoryKey(c.name)!,
      name: c.name,
      category: c.category,
      unit: c.unit,
      quantity: c.quantity,
      useCount: 0,
      fromCatalog: true,
    ),
]);

/// Husstandens [history] og de standardvarer, den ikke selv har en udgave af
/// (samme [itemHistoryKey] -> historikken vinder).
List<ItemHistoryEntry> blendWithCatalog(Iterable<ItemHistoryEntry> history) {
  final own = history.toList();
  final keys = {for (final e in own) e.key};
  return [...own, ...catalogEntries.where((e) => !keys.contains(e.key))];
}

/// Et varenavn eller en søgning, klar til sammenligning: små bogstaver og
/// enkelt mellemrum.
String normalizeItemQuery(String s) =>
    s.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

final _wordSeparator = RegExp(r'[\s\-/,.()]+');

/// Begynder et af ordene i [name] med [query]? `hak` og `oks` passer begge på
/// `Hakket oksekød`, uanset store/små bogstaver.
bool matchesWordStart(String name, String query) {
  final q = normalizeItemQuery(query);
  final n = normalizeItemQuery(name);
  final words = n.split(_wordSeparator).where((w) => w.isNotEmpty);
  // Søgningen kan række over flere ord ("hakket ok"), så hvert ordstart
  // sammenlignes med resten af navnet derfra.
  var offset = 0;
  for (final word in words) {
    final start = n.indexOf(word, offset);
    offset = start + word.length;
    if (n.substring(start).startsWith(q)) return true;
  }
  return false;
}

/// Op til [limit] forslag til det brugeren har skrevet. Matcher på starten af
/// et ord (`hak` og `oks` finder begge `Hakket oksekød`), uanset store/små
/// bogstaver. Historikken står altid før standardvarerne: mest brugte først,
/// derefter senest brugte. Blandt standardvarerne kommer dem, hvis navn
/// begynder med det skrevne, først. En vare der er
/// identisk med det skrevne foreslås ikke (så er der intet at hjælpe med).
List<ItemHistoryEntry> suggestItems(
  Iterable<ItemHistoryEntry> entries,
  String query, {
  int limit = ItemHistoryLimits.maxSuggestions,
}) {
  final q = normalizeItemQuery(query);
  if (q.isEmpty) return const [];

  bool matches(ItemHistoryEntry e) =>
      normalizeItemQuery(e.name) != q && matchesWordStart(e.name, q);

  final hits = entries.where(matches).toList()
    ..sort((a, b) {
      if (a.fromCatalog != b.fromCatalog) return a.fromCatalog ? 1 : -1;
      if (a.fromCatalog) {
        // "mæ" skal give "Mælk" før "Laktosefri mælk".
        final as = normalizeItemQuery(a.name).startsWith(q);
        final bs = normalizeItemQuery(b.name).startsWith(q);
        if (as != bs) return as ? -1 : 1;
      }
      final byCount = b.useCount.compareTo(a.useCount);
      if (byCount != 0) return byCount;
      final al = a.lastUsed, bl = b.lastUsed;
      if (al != null && bl != null) {
        final byTime = bl.compareTo(al);
        if (byTime != 0) return byTime;
      } else if (al != null) {
        return -1;
      } else if (bl != null) {
        return 1;
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  return hits.take(limit).toList();
}

/// Egne kategorier fra historikken, dvs. dem der ikke er standardkategorier.
/// Unikke og alfabetisk.
List<String> customCategoriesFrom(
  Iterable<ItemHistoryEntry> entries,
  Iterable<String> defaults,
) {
  final known = defaults.toSet();
  final result = {
    for (final e in entries)
      if (!known.contains(e.category)) e.category,
  }.toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return result;
}
