import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/item_history.dart';
import '../../core/models/meal_type.dart';
import '../../core/models/pantry_item.dart';
import '../../core/models/recipe.dart';
import '../../core/services/meal_plan_dates.dart';
import '../../core/services/pantry_deduction.dart';
import '../profile/household_provider.dart';
import '../recipes/recipe_mapping.dart';

/// Så mange dage tilbage trækkes der fra, og så længe kan en ret fortrydes.
const mealDeductionDays = 14;

/// Dagen [days] dage før [date] (sommertidssikkert).
DateTime daysBefore(DateTime date, int days) =>
    DateTime(date.year, date.month, date.day - days);

/// En ret fra madplanen, der er trukket fra Køleskabet.
class DeductedMeal {
  /// Dagen retten stod på, `yyyy-MM-dd`.
  final String date;

  /// Nøglen på måltidet ([MealType.key]).
  final String slot;
  final String title;
  final List<PantryTake> takes;

  /// Varer der ikke kunne trækkes fra, se [PantryDeduction.skipped].
  final List<String> skipped;

  const DeductedMeal({
    required this.date,
    required this.slot,
    required this.title,
    required this.takes,
    required this.skipped,
  });

  String get key => '$date/$slot';

  Map<String, dynamic> toMap() => {
        'date': date,
        'slot': slot,
        'title': title,
        'takes': [for (final take in takes) take.toMap()],
        'skipped': skipped,
      };

  static DeductedMeal? fromMap(Object? raw) {
    if (raw
        case {
          'date': final String date,
          'slot': final String slot,
          'title': final String title,
          'takes': final List takes,
          'skipped': final List skipped,
        } when DateTime.tryParse(date) != null) {
      return DeductedMeal(
        date: date,
        slot: slot,
        title: title,
        takes: takes.map(PantryTake.fromMap).nonNulls.toList(),
        skipped: skipped.whereType<String>().toList(),
      );
    }
    return null;
  }
}

/// Husstandens fælles log (`pantry_state/meals`).
class MealDeductionLog {
  /// Sidste dag, der er trukket fra, `yyyy-MM-dd`.
  final String through;

  /// Retter der endnu kan ses og fortrydes, ældste først.
  final List<DeductedMeal> meals;

  const MealDeductionLog({required this.through, required this.meals});

  /// `null` hvis dokumentet mangler eller ikke kan læses.
  static MealDeductionLog? fromMap(Map<String, dynamic>? map) {
    final through = map?['through'];
    if (through is! String || DateTime.tryParse(through) == null) return null;
    final meals = map?['meals'];
    return MealDeductionLog(
      through: through,
      meals: [
        if (meals is List) ...meals.map(DeductedMeal.fromMap).nonNulls,
      ],
    );
  }

  Map<String, dynamic> toMap() => {
        'through': through,
        'meals': [for (final meal in meals) meal.toMap()],
      };
}

/// Trækker madplanens retter fra Køleskabet, når dagen er gået.
///
/// Der er ingen server, så den første telefon, der åbner appen efter dagen, gør
/// det. Alt sker i én transaktion, der også flytter [MealDeductionLog.through]:
/// åbner to telefoner samtidig, ser den sidste, at dagen er taget. Uden
/// forbindelse fejler kaldet, intet er ændret, og dagen tages næste gang.
class MealDeductionService {
  final FirebaseFirestore? _override;
  final DateTime Function() _now;

  MealDeductionService({FirebaseFirestore? firestore, DateTime Function()? now})
      : _override = firestore,
        _now = now ?? DateTime.now;

  FirebaseFirestore get _firestore => _override ?? FirebaseFirestore.instance;

  DocumentReference<Map<String, dynamic>> _household(String householdId) =>
      _firestore.collection('households').doc(householdId);

  DocumentReference<Map<String, dynamic>> _logDoc(String householdId) =>
      _household(householdId).collection('pantry_state').doc('meals');

  Stream<MealDeductionLog?> watch(String householdId) => _logDoc(householdId)
      .snapshots()
      .map((doc) => MealDeductionLog.fromMap(doc.data()));

  /// Trækker alle dage før [today] fra, som ikke er taget endnu.
  Future<void> run(String householdId, DateTime today) async {
    final household = _household(householdId);
    final yesterday = dateKey(daysBefore(today, 1));
    const server = GetOptions(source: Source.server);

    // En transaktion kan ikke søge. Hent derfor navne og opskrifter først (fra
    // serveren: en tom lokal kopi ville få retten sprunget over for altid);
    // mængder og madplan læses i transaktionen.
    final pantryNames = {
      for (final doc
          in (await household.collection('pantry_items').get(server)).docs)
        if (PantryItem.fromMap(doc.id, doc.data()) case final item?)
          doc.id: itemHistoryKey(item.name),
    };
    final recipes = pantryNames.isEmpty
        ? const <String, Recipe>{}
        : await _recipes(householdId, server);

    await _firestore.runTransaction((tx) async {
      final logDoc = _logDoc(householdId);
      final log = MealDeductionLog.fromMap((await tx.get(logDoc)).data());
      if (log == null) {
        // Første gang: dage fra før funktionen kom til, trækkes ikke fra.
        tx.set(logDoc,
            MealDeductionLog(through: yesterday, meals: const []).toMap());
        return;
      }
      if (log.through.compareTo(yesterday) >= 0) return;

      final oldest = dateKey(daysBefore(today, mealDeductionDays));
      final days = [
        for (var i = mealDeductionDays; i >= 1; i--) daysBefore(today, i),
      ].where((day) => dateKey(day).compareTo(log.through) > 0).toList();

      // Alle læsninger før skrivninger.
      final plans = <String, Map<String, dynamic>?>{};
      if (recipes.isNotEmpty) {
        for (final id in {for (final day in days) locate(day).weekId}) {
          plans[id] =
              (await tx.get(household.collection('meal_plans').doc(id))).data();
        }
      }
      final planned = [
        for (final day in days)
          for (final type in MealType.values)
            if (recipes[_recipeId(plans, day, type)] case final recipe?)
              (date: dateKey(day), slot: type.key, recipe: recipe),
      ];
      final needed = {
        for (final meal in planned)
          for (final i in meal.recipe.ingredients) itemHistoryKey(i.name),
      };
      final before = <String, PantryItem>{};
      for (final MapEntry(key: id, value: name) in pantryNames.entries) {
        if (!needed.contains(name)) continue;
        final doc = await tx.get(household.collection('pantry_items').doc(id));
        final data = doc.data();
        final item = data == null ? null : PantryItem.fromMap(id, data);
        if (item != null) before[id] = item;
      }

      var items = before.values.toList();
      final meals = <DeductedMeal>[];
      for (final meal in planned) {
        final result = deductIngredients(items, meal.recipe.ingredients);
        items = result.items;
        if (result.takes.isEmpty && result.skipped.isEmpty) continue;
        meals.add(DeductedMeal(
          date: meal.date,
          slot: meal.slot,
          title: meal.recipe.title,
          // Enheden fra før alle retterne, så "1 l" igen bliver til "1 l", når
          // flere retter fra samme linje fortrydes.
          takes: [
            for (final take in result.takes)
              take.withUnit(before[take.id]!.unit),
          ],
          skipped: result.skipped,
        ));
      }

      final after = {for (final item in items) item.id: item};
      for (final MapEntry(key: id, value: old) in before.entries) {
        final doc = household.collection('pantry_items').doc(id);
        final item = after[id];
        if (item == null) {
          tx.delete(doc);
        } else if (item.quantity != old.quantity || item.unit != old.unit) {
          tx.update(doc, _amountFields(item));
        }
      }
      tx.set(
        logDoc,
        MealDeductionLog(through: yesterday, meals: [
          for (final meal in log.meals)
            if (meal.date.compareTo(oldest) >= 0) meal,
          ...meals,
        ]).toMap(),
      );
    });
  }

  /// Retten blev ikke lavet: lægger det, den tog, tilbage i Køleskabet. Er den
  /// allerede fortrudt (fx på en anden telefon), sker der intet.
  Future<void> undo(String householdId, DeductedMeal meal) {
    final pantry = _household(householdId).collection('pantry_items');
    return _firestore.runTransaction((tx) async {
      final logDoc = _logDoc(householdId);
      final log = MealDeductionLog.fromMap((await tx.get(logDoc)).data());
      final stored = log?.meals.where((m) => m.key == meal.key).firstOrNull;
      if (log == null || stored == null) return;

      final current = <String, PantryItem?>{};
      for (final take in stored.takes) {
        final data = (await tx.get(pantry.doc(take.id))).data();
        current[take.id] =
            data == null ? null : PantryItem.fromMap(take.id, data);
      }

      for (final take in stored.takes) {
        final line = current[take.id];
        final restored = line == null ? null : restoreTake(line, take);
        if (restored != null) {
          tx.update(pantry.doc(take.id), _amountFields(restored));
        } else {
          // Linjen er brugt op eller lavet om til noget andet imens.
          final doc = line == null ? pantry.doc(take.id) : pantry.doc();
          tx.set(doc, restoredItem(take, doc.id, _now()).toMap());
        }
      }
      tx.set(logDoc, _without(log, {stored.key}).toMap());
    });
  }

  /// Fjerner [meals] fra listen uden at ændre Køleskabet. Retter, en anden
  /// telefon har lagt til imens, bliver stående.
  Future<void> dismiss(String householdId, Iterable<DeductedMeal> meals) {
    final keys = {for (final meal in meals) meal.key};
    return _firestore.runTransaction((tx) async {
      final logDoc = _logDoc(householdId);
      final log = MealDeductionLog.fromMap((await tx.get(logDoc)).data());
      if (log != null) tx.set(logDoc, _without(log, keys).toMap());
    });
  }

  MealDeductionLog _without(MealDeductionLog log, Set<String> keys) =>
      MealDeductionLog(through: log.through, meals: [
        for (final meal in log.meals)
          if (!keys.contains(meal.key)) meal,
      ]);

  Map<String, dynamic> _amountFields(PantryItem item) => {
        'quantity': item.quantity,
        'unit': item.unit,
        'updatedAt': _now().millisecondsSinceEpoch,
      };

  /// De opskrifter husstanden kan bruge; samme søgning som `recipesProvider`.
  Future<Map<String, Recipe>> _recipes(
      String householdId, GetOptions options) async {
    final docs = await _firestore
        .collection('recipes')
        .where(Filter.or(
          Filter('householdId', isEqualTo: householdId),
          Filter('householdId', isNull: true),
        ))
        .get(options);
    return {
      for (final doc in docs.docs) doc.id: recipeFromMap(doc.id, doc.data()),
    };
  }

  String? _recipeId(
      Map<String, Map<String, dynamic>?> plans, DateTime day, MealType type) {
    final at = locate(day);
    if (plans[at.weekId]?['days'] case final Map days) {
      if (days[at.dayName] case final Map slots) {
        if (slots[type.key] case final Map slot) {
          final id = slot['recipeId'];
          return id is String ? id : null;
        }
      }
    }
    return null;
  }
}

final mealDeductionServiceProvider =
    Provider<MealDeductionService>((ref) => MealDeductionService());

/// Loggen sammen med den husstand, den hører til.
typedef HouseholdDeductions = ({String householdId, MealDeductionLog? log});

final mealDeductionProvider = StreamProvider<HouseholdDeductions>((ref) {
  final householdId = ref.watch(householdProvider.select((h) => h.householdId));
  if (householdId == null) return const Stream.empty();
  return ref
      .watch(mealDeductionServiceProvider)
      .watch(householdId)
      .map((log) => (householdId: householdId, log: log));
});
