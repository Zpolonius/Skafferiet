// #32, kanttilfælde fra testrunden: skrivninger, netstatus og kontosletning.
// ignore_for_file: subtype_of_sealed_class
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:firebase_storage_mocks/firebase_storage_mocks.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skafferiet/core/models/recipe_rating.dart';
import 'package:skafferiet/core/providers/connectivity_provider.dart';
import 'package:skafferiet/core/services/rating_service.dart';
import 'package:skafferiet/features/profile/account_deletion_service.dart';
import 'package:skafferiet/features/recipes/rating_provider.dart';

class _MockFirestore extends Mock implements FirebaseFirestore {}

class _MockCollection extends Mock
    implements CollectionReference<Map<String, dynamic>> {}

class _MockDoc extends Mock
    implements DocumentReference<Map<String, dynamic>> {}

class _CountingService extends RatingService {
  int fetches = 0;
  _CountingService(FirebaseFirestore db) : super(firestore: db, uid: 'me');

  @override
  Future<RatingSummary> fetchSummary(String recipeId) {
    fetches++;
    return super.fetchSummary(recipeId);
  }
}

/// Som Firestore, når collection group-indekset mangler.
class _NoIndexFirestore extends FakeFirebaseFirestore {
  @override
  CollectionReference<Map<String, dynamic>> collectionGroup(
          String collectionPath) =>
      throw FirebaseException(
          plugin: 'cloud_firestore', code: 'failed-precondition');
}

void main() {
  setUpAll(() => registerFallbackValue(<String, dynamic>{}));

  test('en ændring bevarer det gemte createdAt', () async {
    final db = FakeFirebaseFirestore();
    final created = Timestamp.fromDate(DateTime.utc(2026, 2, 1));
    final doc = db.doc('recipes/r/ratings/me');
    await doc.set(
        {'uid': 'me', 'stars': 3, 'createdAt': created, 'updatedAt': created});

    await RatingService(firestore: db, uid: 'me')
        .setRating('r', 5, exists: true);

    final data = (await doc.get()).data()!;
    expect(data['stars'], 5);
    expect(data['createdAt'], created);
    expect(data['updatedAt'], isNot(created));
  });

  // Reglerne afviser en opdatering af et manglende dokument med
  // permission-denied (se rules_test/recipe_rating_edge.test.js), og på web kan
  // fejlen være pakket ind (core/services/firestore_errors.dart).
  final removedElsewhere = <String, Object>{
    'not-found':
        FirebaseException(plugin: 'cloud_firestore', code: 'not-found'),
    'permission-denied':
        FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
    'permission-denied, pakket ind (web)':
        Exception('[cloud_firestore/permission-denied] Missing permissions'),
  };
  removedElsewhere.forEach((name, error) {
    test('fjernet fra en anden enhed: oprettes igen ($name)', () async {
      final db = _MockFirestore();
      final recipes = _MockCollection();
      final recipe = _MockDoc();
      final ratings = _MockCollection();
      final doc = _MockDoc();
      when(() => db.collection('recipes')).thenReturn(recipes);
      when(() => recipes.doc('r')).thenReturn(recipe);
      when(() => recipe.collection('ratings')).thenReturn(ratings);
      when(() => ratings.doc('me')).thenReturn(doc);
      when(() => doc.update(any())).thenAnswer((_) => Future.error(error));
      when(() => doc.set(any())).thenAnswer((_) async {});

      await RatingService(firestore: db, uid: 'me')
          .setRating('r', 2, exists: true);

      final sent = verify(() => doc.set(captureAny())).captured.single as Map;
      expect(sent['stars'], 2);
      expect(sent.keys.toSet(), {'uid', 'stars', 'createdAt', 'updatedAt'});
    });
  });

  test('et rigtigt afslag når frem til skærmen', () async {
    final db = _MockFirestore();
    final recipes = _MockCollection();
    final recipe = _MockDoc();
    final ratings = _MockCollection();
    final doc = _MockDoc();
    final denied =
        FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');
    when(() => db.collection('recipes')).thenReturn(recipes);
    when(() => recipes.doc('r')).thenReturn(recipe);
    when(() => recipe.collection('ratings')).thenReturn(ratings);
    when(() => ratings.doc('me')).thenReturn(doc);
    when(() => doc.update(any())).thenAnswer((_) => Future.error(denied));
    when(() => doc.set(any())).thenAnswer((_) => Future.error(denied));

    await expectLater(
        RatingService(firestore: db, uid: 'me').setRating('r', 2, exists: true),
        throwsA(denied));
  });

  test('der hentes ikke gennemsnit, mens appen er offline', () async {
    final service = _CountingService(FakeFirebaseFirestore());
    final offline = StateProvider((ref) => true);
    final c = ProviderContainer(overrides: [
      ratingServiceProvider.overrideWithValue(service),
      isOfflineProvider.overrideWith((ref) => ref.watch(offline)),
    ]);
    addTearDown(c.dispose);
    c.listen(ratingSummaryProvider('r'), (_, __) {});
    await pumpEventQueue();
    expect(service.fetches, 0);
    expect(c.read(ratingSummaryProvider('r')).valueOrNull, isNull);

    c.read(offline.notifier).state = false;
    await pumpEventQueue();
    expect(service.fetches, 1);
    expect(c.read(ratingSummaryProvider('r')).valueOrNull,
        const RatingSummary(count: 0));
  });

  group('kontosletning', () {
    MockFirebaseAuth signedIn() => MockFirebaseAuth(
        signedIn: true, mockUser: MockUser(uid: 'me', email: 'me@example.com'));

    Future<void> delete(FakeFirebaseFirestore db, MockFirebaseAuth auth) =>
        AccountDeletionService(
                auth: auth, firestore: db, storage: MockFirebaseStorage())
            .deleteAccount(password: 'x');

    test('flere bedømmelser end der er plads til i ét batch', () async {
      final db = FakeFirebaseFirestore();
      for (var i = 0; i < 901; i++) {
        await db.doc('recipes/r$i/ratings/me').set({'uid': 'me', 'stars': 3});
      }
      await delete(db, signedIn());
      expect((await db.collectionGroup('ratings').get()).docs, isEmpty);
    });

    test('mangler indekset, er intet andet slettet', () async {
      final db = _NoIndexFirestore();
      final auth = signedIn();
      await db.doc('users/me').set({'householdId': 'HH'});
      await db.doc('users/me/blocked_authors/x').set({'name': 'X'});
      await db.doc('reports/a_me').set({'reportedBy': 'me'});
      await db.doc('households/HH').set({
        'members': ['me'],
        'admin': 'me'
      });
      await db.doc('recipes/p').set(
          {'householdId': 'HH', 'createdBy': 'me', 'visibility': 'public'});

      await expectLater(
          delete(db, auth), throwsA(isA<AccountDeletionException>()));

      for (final path in [
        'users/me',
        'users/me/blocked_authors/x',
        'reports/a_me',
        'households/HH',
        'recipes/p'
      ]) {
        expect((await db.doc(path).get()).exists, true, reason: path);
      }
      expect(auth.currentUser, isNotNull);
    });
  });
}
