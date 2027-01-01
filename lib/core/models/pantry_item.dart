import '../../features/grocery/grocery_defaults.dart';

/// Grænser for en vare i Køleskabet. Samme som for faste varer, og de skal
/// holdes i trit med `firestore.rules` (`pantry_items`).
class PantryItemLimits {
  static const maxName = 80;
  static const maxQuantity = 10;
  static const maxUnit = 20;
  static const maxCategory = 40;
}

/// En madvare husstanden har hjemme (`households/{id}/pantry_items`).
class PantryItem {
  final String id;
  final String name;
  final String quantity;
  final String? unit;
  final String category;
  final DateTime createdAt;
  final DateTime updatedAt;

  const PantryItem({
    required this.id,
    required this.name,
    required this.quantity,
    this.unit,
    required this.category,
    required this.createdAt,
    required this.updatedAt,
  });

  Map<String, dynamic> toMap() => {
        'name': name,
        'quantity': quantity,
        'unit': unit,
        'category': category,
        'createdAt': createdAt.millisecondsSinceEpoch,
        'updatedAt': updatedAt.millisecondsSinceEpoch,
      };

  /// `null` hvis dokumentet mangler navn (så ignoreres det).
  static PantryItem? fromMap(String id, Map<String, dynamic> map) {
    final name = map['name'];
    if (name is! String || name.trim().isEmpty) return null;
    final quantity = map['quantity'];
    final unit = map['unit'];
    final category = map['category'];
    final createdAt = map['createdAt'];
    final updatedAt = map['updatedAt'];
    final created = createdAt is int ? createdAt : 0;
    return PantryItem(
      id: id,
      name: name,
      quantity: quantity is String ? quantity : '',
      unit: unit is String && unit.isNotEmpty ? unit : null,
      category: normalizeGroceryCategory(category is String ? category : null),
      createdAt: DateTime.fromMillisecondsSinceEpoch(created),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
          updatedAt is int ? updatedAt : created),
    );
  }
}

/// Det brugeren har skrevet i "Rediger vare".
typedef PantryItemEdit = ({
  String name,
  String quantity,
  String? unit,
  String category,
});

/// Kun de felter [edit] ændrer i forhold til [item], som brugeren så den, da
/// dialogen blev åbnet. Så overskrives det, en anden har rettet imens, ikke.
Map<String, dynamic> changedPantryFields(
        PantryItem item, PantryItemEdit edit) =>
    {
      if (edit.name != item.name) 'name': edit.name,
      if (edit.quantity != item.quantity) 'quantity': edit.quantity,
      if (edit.unit != item.unit) 'unit': edit.unit,
      if (edit.category != item.category) 'category': edit.category,
    };

/// Varerne grupperet efter kategori i butiksrækkefølge, og alfabetisk i hver.
Map<String, List<PantryItem>> groupPantryItems(Iterable<PantryItem> items) {
  final groups = <String, List<PantryItem>>{};
  for (final item in items) {
    groups.putIfAbsent(item.category, () => []).add(item);
  }
  return {
    for (final category in sortGroceryCategories(groups.keys))
      category: groups[category]!
        ..sort((a, b) {
          final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
          return byName != 0 ? byName : a.createdAt.compareTo(b.createdAt);
        }),
  };
}
