// #32: bedømmelser og de eksisterende dataveje - deling, kopier og
// kontosletning. (Sikkerhedsreglerne testes i rules_test/recipe_rating.test.js.)
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:firebase_storage_mocks/firebase_storage_mocks.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skafferiet/core/models/recipe.dart';
import 'package:skafferiet/features/profile/account_deletion_service.dart';
import 'package:skafferiet/features/profile/household_provider.dart';
import 'package:skafferiet/features/recipes/recipe_mapping.dart';
import 'package:skafferiet/features/recipes/recipes_provider.dart';

class _Household extends StateNotifier<HouseholdState>
    with Mock
    implements HouseholdNotifier {
  _Household() : super(HouseholdState(householdId: 'HH'));
}

Recipe _recipe(RecipeVisibility visibility) => Recipe(
      id: 'r',
      title: 'Lasagne',
      calories: 400,
      time: '30 min',
      category: RecipeCategory.aftensmad,
      visibility: visibility,
    );

void main() {
  late FakeFirebaseFirestore db;
  late MockFirebaseAuth auth;

  setUp(() {
    db = FakeFirebaseFirestore();
    auth = MockFirebaseAuth(
      signedIn: true,
      mockUser:
          MockUser(uid: 'me', email: 'me@example.com', displayName: 'Mette'),
    );
  });

  Future<bool> exists(String path) async => (await db.doc(path).get()).exists;

  Future<void> rate(String recipeId, String uid, int stars) => db
      .doc('recipes/$recipeId/ratings/$uid')
      .set({'uid': uid, 'stars': stars});

  group('deling og kopier', () {
    late ProviderContainer container;
    late RecipesNotifier notifier;

    Future<void> start(RecipeVisibility stored) async {
      await db.doc('recipes/r').set({
        ...recipeToFields(_recipe(stored)),
        'householdId': 'HH',
        'createdBy': 'me',
      });
      await rate('r', 'me', 5);
      await rate('r', 'bo', 2);
      container = ProviderContainer(overrides: [
        householdProvider.overrideWith((ref) => _Household()),
        recipesProvider
            .overrideWith(() => RecipesNotifier(firestore: db, auth: auth)),
      ]);
      addTearDown(container.dispose);
      notifier = container.read(recipesProvider.notifier);
    }

    test('deles opskriften, fjernes forfatterens egen bedømmelse', () async {
      await start(RecipeVisibility.household);
      await notifier.updateRecipe(_recipe(RecipeVisibility.public));
      expect(await exists('recipes/r/ratings/me'), false);
      expect(await exists('recipes/r/ratings/bo'), true,
          reason: 'husstandens øvrige bedømmelser bevares');
      expect((await db.doc('recipes/r').get()).data()!['visibility'], 'public');
    });

    test('en almindelig rettelse beholder bedømmelserne', () async {
      await start(RecipeVisibility.household);
      await notifier.updateRecipe(_recipe(RecipeVisibility.household));
      expect(await exists('recipes/r/ratings/me'), true);
    });

    test('en kopi starter uden bedømmelser', () async {
      await start(RecipeVisibility.household);
      final copy =
          await notifier.copyToHousehold(_recipe(RecipeVisibility.public));
      expect(copy.id, isNot('r'));
      final ratings = await db.collection('recipes/${copy.id}/ratings').get();
      expect(ratings.docs, isEmpty);
    });
  });

  group('kontosletning', () {
    Future<void> delete() => AccountDeletionService(
          auth: auth,
          firestore: db,
          storage: MockFirebaseStorage(),
        ).deleteAccount(password: 'x');

    Future<void> seed() async {
      // Opskriften 'a' findes, 'væk' er slettet; begge har min bedømmelse.
      await db.doc('recipes/a').set({'householdId': 'OTHER', 'createdBy': 'x'});
      await rate('a', 'me', 4);
      await rate('væk', 'me', 3);
      await rate('a', 'you', 1);
    }

    Future<void> expectCleaned() async {
      expect(await exists('recipes/a/ratings/me'), false);
      expect(await exists('recipes/væk/ratings/me'), false);
      expect(await exists('recipes/a/ratings/you'), true);
    }

    test('uden husstand', () async {
      await seed();
      await db.doc('users/me').set({'displayName': 'Mig'});
      await delete();
      await expectCleaned();
    });

    test('eneste medlem', () async {
      await seed();
      await db.doc('users/me').set({'householdId': 'HH'});
      await db.doc('households/HH').set({
        'members': ['me'],
        'admin': 'me'
      });
      await delete();
      await expectCleaned();
    });

    test('med andre i husstanden', () async {
      await seed();
      await db.doc('users/me').set({'householdId': 'HH'});
      await db.doc('households/HH').set({
        'members': ['me', 'p'],
        'admin': 'me'
      });
      await delete();
      await expectCleaned();
    });
  });
}
