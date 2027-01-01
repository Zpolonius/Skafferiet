import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/pantry_item.dart';
import '../profile/household_provider.dart';
import 'pantry_repository.dart';

final pantryRepositoryProvider = Provider<PantryRepository>(
  (ref) => FirestorePantryRepository(),
);

/// Husstandens køleskab, live.
final pantryProvider = StreamProvider.autoDispose<List<PantryItem>>((ref) {
  final householdId = ref.watch(householdProvider.select((h) => h.householdId));
  // Husstanden er ikke hentet endnu: bliv ved med at vise "henter", ikke "tomt".
  if (householdId == null) return const Stream.empty();
  return ref.watch(pantryRepositoryProvider).watch(householdId);
});
