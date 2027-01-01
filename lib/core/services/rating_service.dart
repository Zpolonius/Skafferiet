import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/recipe_rating.dart';
import 'firestore_errors.dart';

/// Bedømmelser af opskrifter (#32) i `recipes/{recipeId}/ratings/{uid}`: højst
/// én pr. bruger pr. opskrift. Hvem der må hvad står i firestore.rules.
class RatingService {
  final FirebaseFirestore _firestore;
  final String? _uid;

  RatingService({required FirebaseFirestore firestore, required String? uid})
      : _firestore = firestore,
        _uid = uid;

  String get _requireUid {
    final uid = _uid;
    if (uid == null) throw StateError('Du skal være logget ind');
    return uid;
  }

  CollectionReference<Map<String, dynamic>> _ratings(String recipeId) =>
      _firestore.collection('recipes').doc(recipeId).collection('ratings');

  /// Antal og gennemsnit, beregnet af serveren (kræver netforbindelse).
  Future<RatingSummary> fetchSummary(String recipeId) async {
    final result =
        await _ratings(recipeId).aggregate(count(), average('stars')).get();
    return RatingSummary(
      count: result.count ?? 0,
      average: result.getAverage('stars'),
    );
  }

  /// Brugerens egen bedømmelse (null, hvis der ingen er). Virker offline.
  Stream<int?> watchOwnRating(String recipeId) {
    final uid = _uid;
    if (uid == null) return Stream.value(null);
    return _ratings(recipeId).doc(uid).snapshots().map((doc) {
      final stars = doc.data()?['stars'];
      return stars is int ? stars : null;
    });
  }

  /// Gemmer brugerens bedømmelse. Med [exists] ændres den eksisterende, så
  /// `createdAt` bevares.
  Future<void> setRating(String recipeId, int stars,
      {bool exists = false}) async {
    if (stars < minStars || stars > maxStars) {
      throw ArgumentError.value(stars, 'stars');
    }
    final uid = _requireUid;
    final doc = _ratings(recipeId).doc(uid);
    if (exists) {
      try {
        await doc.update(
            {'stars': stars, 'updatedAt': FieldValue.serverTimestamp()});
        return;
      } catch (e) {
        // Fjernet fra en anden enhed i mellemtiden: opret den igen. Reglerne
        // svarer permission-denied, når dokumentet ikke findes. Er det et
        // rigtigt afslag, afvises set() herunder også.
        if (!isFirestoreError(e, 'not-found') &&
            !isFirestoreError(e, 'permission-denied')) {
          rethrow;
        }
      }
    }
    await doc.set({
      'uid': uid,
      'stars': stars,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> removeRating(String recipeId) async =>
      _ratings(recipeId).doc(_requireUid).delete();
}
