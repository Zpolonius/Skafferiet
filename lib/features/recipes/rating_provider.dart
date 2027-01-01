import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/recipe.dart';
import '../../core/models/recipe_rating.dart';
import '../../core/providers/connectivity_provider.dart';
import '../../core/services/rating_service.dart';
import 'recipes_provider.dart';

final ratingServiceProvider = Provider<RatingService>((ref) {
  return RatingService(
    firestore: FirebaseFirestore.instance,
    uid: ref.watch(currentUserIdProvider),
  );
});

/// Antal og gennemsnit for én opskrift.
///
/// Kun et vellykket svar huskes (så scroll ikke henter igen). Offline kastes
/// der, så `valueOrNull` beholder det sidst kendte tal, og der hentes igen, når
/// nettet er tilbage. Der lyttes (i stedet for at watche) på netstatus, så et
/// husket tal ikke smides væk for kort, der er scrollet ud af syne.
final ratingSummaryProvider = FutureProvider.autoDispose
    .family<RatingSummary, String>((ref, recipeId) async {
  // Servicen først: uden Firebase er der heller ingen grund til at spørge om net.
  final service = ref.watch(ratingServiceProvider);
  ref.listen(isOfflineProvider, (wasOffline, offline) {
    if (wasOffline == true && !offline) ref.invalidateSelf();
  });
  if (ref.read(isOfflineProvider)) throw StateError('Ingen netforbindelse');
  final summary = await service.fetchSummary(recipeId);
  ref.keepAlive();
  return summary;
});

/// Brugerens egen bedømmelse af én opskrift.
final ownRatingProvider =
    StreamProvider.autoDispose.family<int?, String>((ref, recipeId) {
  return ref.watch(ratingServiceProvider).watchOwnRating(recipeId);
});

/// Skaberen må ikke bedømme sin egen opskrift, når den er delt, skjult eller
/// global. Samme betingelse som `mayRate` i firestore.rules.
bool canRateRecipe(Recipe recipe, String uid) =>
    recipe.createdBy != uid ||
    (recipe.visibility == RecipeVisibility.household &&
        recipe.householdId != null);

/// Skrivninger af egen bedømmelse. Når serveren har bekræftet, hentes
/// gennemsnittet igen (også selvom skærmen er lukket imens).
class RatingActions {
  final Ref _ref;
  RatingActions(this._ref);

  Future<void> set(String recipeId, int stars, {required bool exists}) async {
    await _ref
        .read(ratingServiceProvider)
        .setRating(recipeId, stars, exists: exists);
    _ref.invalidate(ratingSummaryProvider(recipeId));
  }

  Future<void> remove(String recipeId) async {
    await _ref.read(ratingServiceProvider).removeRating(recipeId);
    _ref.invalidate(ratingSummaryProvider(recipeId));
  }
}

final ratingActionsProvider = Provider<RatingActions>(RatingActions.new);
