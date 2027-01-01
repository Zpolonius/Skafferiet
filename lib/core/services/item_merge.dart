import '../../shared/utils/number_format.dart';
import '../models/item_history.dart';
import '../models/recipe_units.dart';

/// En vare som sammenlægningsreglen ser den: uafhængig af, om den står på
/// indkøbslisten, i Køleskabet eller i en opskrift.
typedef MergeableItem = ({String name, String quantity, String? unit});

/// Den samlede mængde, når [added] lægges oveni [existing], skrevet med
/// [formatQuantity]. `null` når de skal have hver sin linje:
///
/// * navnene er ikke ens efter [itemHistoryKey] (store/små bogstaver og
///   mellemrum er ligegyldige)
/// * enhederne er ikke ens (to manglende enheder er ens; der omregnes ikke
///   mellem fx g og kg)
/// * en af mængderne er ikke et tal ("½", "en rest")
/// * summen er for lang at gemme ([ItemHistoryLimits.maxQuantity])
///
/// Regler der kun gælder ét sted, fx at en linje på indkøbslisten skal være
/// ukrydset, hører til hos kalderen.
String? mergedQuantity(MergeableItem existing, MergeableItem added) {
  final key = itemHistoryKey(added.name);
  if (key == null || key != itemHistoryKey(existing.name)) return null;
  if (_unitKey(added.unit) != _unitKey(existing.unit)) return null;
  final a = parseDanishQuantity(existing.quantity);
  final b = parseDanishQuantity(added.quantity);
  if (a == null || b == null) return null;
  final sum = formatQuantity(a + b);
  return sum.length > ItemHistoryLimits.maxQuantity ? null : sum;
}

String _unitKey(String? unit) => canonicalUnit(unit ?? '').toLowerCase();
