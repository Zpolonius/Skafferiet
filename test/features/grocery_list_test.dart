// ignore_for_file: subtype_of_sealed_class

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skafferiet/features/grocery/grocery_provider.dart';
import 'package:skafferiet/features/profile/household_provider.dart';

class MockFirestore extends Mock implements FirebaseFirestore {}
class MockFirebaseAuth extends Mock implements FirebaseAuth {}
class MockUser extends Mock implements User {}
class MockCollectionReference extends Mock implements CollectionReference<Map<String, dynamic>> {}
class MockDocumentReference extends Mock implements DocumentReference<Map<String, dynamic>> {}
class MockQuery extends Mock implements Query<Map<String, dynamic>> {}
class MockQuerySnapshot extends Mock implements QuerySnapshot<Map<String, dynamic>> {
  @override
  List<QueryDocumentSnapshot<Map<String, dynamic>>> get docs => [];
}
class MockDocumentSnapshot extends Mock implements DocumentSnapshot<Map<String, dynamic>> {
  @override
  bool get exists => false;
}
class MockWriteBatch extends Mock implements WriteBatch {}

void main() {
  setUpAll(() {
    // Mocktail kræver fallback-værdier for typer brugt med any()
    registerFallbackValue(MockDocumentReference());
    registerFallbackValue(SetOptions(merge: true));
  });

  group('GroceryListNotifier Tests', () {
    late MockFirestore mockFirestore;
    late MockFirebaseAuth mockAuth;
    late MockUser mockUser;

    setUp(() {
      mockFirestore = MockFirestore();
      mockAuth = MockFirebaseAuth();
      mockUser = MockUser();

      when(() => mockAuth.currentUser).thenReturn(mockUser);
      when(() => mockUser.uid).thenReturn('test-uid');
      when(() => mockUser.email).thenReturn('test@example.com');

      final mockUsersCollection = MockCollectionReference();
      final mockInvitesCollection = MockCollectionReference();
      when(() => mockFirestore.collection('users')).thenReturn(mockUsersCollection);
      when(() => mockFirestore.collection('invitations')).thenReturn(mockInvitesCollection);

      final mockUserDocRef = MockDocumentReference();
      when(() => mockUsersCollection.doc(any())).thenReturn(mockUserDocRef);
      when(() => mockUserDocRef.snapshots()).thenAnswer((_) => Stream.value(MockDocumentSnapshot()));

      final mockQuery = MockQuery();
      when(() => mockInvitesCollection.where(any(), isEqualTo: any(named: 'isEqualTo'))).thenReturn(mockQuery);
      when(() => mockQuery.where(any(), isEqualTo: any(named: 'isEqualTo'))).thenReturn(mockQuery);
      when(() => mockQuery.snapshots()).thenAnswer((_) => Stream.value(MockQuerySnapshot()));
    });

    test('reorderItems skriver korrekte sortOrder-værdier til Firestore', () async {
      // authStateChanges streamer ikke for at undgå lifecycle-issues
      when(() => mockAuth.authStateChanges()).thenAnswer((_) => const Stream.empty());

      final mockBatch = MockWriteBatch();
      final mockHouseholdsCollection = MockCollectionReference();
      final mockHouseholdDoc = MockDocumentReference();
      final mockGroceryCollection = MockCollectionReference();
      final mockItemDoc1 = MockDocumentReference();
      final mockItemDoc2 = MockDocumentReference();
      final mockItemDoc3 = MockDocumentReference();

      when(() => mockFirestore.collection('households')).thenReturn(mockHouseholdsCollection);
      when(() => mockHouseholdsCollection.doc(any())).thenReturn(mockHouseholdDoc);
      when(() => mockHouseholdDoc.collection('grocery_list')).thenReturn(mockGroceryCollection);
      when(() => mockGroceryCollection.doc('id-1')).thenReturn(mockItemDoc1);
      when(() => mockGroceryCollection.doc('id-2')).thenReturn(mockItemDoc2);
      when(() => mockGroceryCollection.doc('id-3')).thenReturn(mockItemDoc3);

      when(() => mockFirestore.batch()).thenReturn(mockBatch);
      when(() => mockBatch.update(any(), any())).thenReturn(null);
      when(() => mockBatch.commit()).thenAnswer((_) async {});

      final container = ProviderContainer(
        overrides: [
          householdProvider.overrideWith((ref) => HouseholdNotifier(
            firestore: mockFirestore,
            auth: mockAuth,
          )),
          groceryListProvider.overrideWith(() => GroceryListNotifier(
            firestore: mockFirestore,
          )),
        ],
      );
      addTearDown(container.dispose);

      // Sæt householdId direkte på state
      container.read(householdProvider.notifier).state =
          HouseholdState(householdId: 'hh-123');

      await container.read(groceryListProvider.notifier).reorderItems(
        ['id-1', 'id-2', 'id-3'],
      );

      verify(() => mockBatch.update(mockItemDoc1, {'sortOrder': 0})).called(1);
      verify(() => mockBatch.update(mockItemDoc2, {'sortOrder': 1})).called(1);
      verify(() => mockBatch.update(mockItemDoc3, {'sortOrder': 2})).called(1);
      verify(() => mockBatch.commit()).called(1);
    });

    test('reorderItems gør ingenting når householdId er null', () async {
      when(() => mockAuth.authStateChanges()).thenAnswer((_) => const Stream.empty());

      final mockBatch = MockWriteBatch();
      when(() => mockFirestore.batch()).thenReturn(mockBatch);

      final container = ProviderContainer(
        overrides: [
          householdProvider.overrideWith((ref) => HouseholdNotifier(
            firestore: mockFirestore,
            auth: mockAuth,
          )),
          groceryListProvider.overrideWith(() => GroceryListNotifier(
            firestore: mockFirestore,
          )),
        ],
      );
      addTearDown(container.dispose);

      // householdId er null (HouseholdState default)
      await container.read(groceryListProvider.notifier).reorderItems(['id-1', 'id-2']);

      verifyNever(() => mockBatch.commit());
    });

    test('henter stadig (ikke en tom liste), når der ikke er en husstand endnu', () async {
      when(() => mockAuth.authStateChanges()).thenAnswer((_) => Stream.value(mockUser));

      final container = ProviderContainer(
        overrides: [
          householdProvider.overrideWith((ref) => HouseholdNotifier(
            firestore: mockFirestore,
            auth: mockAuth,
          )),
          groceryListProvider.overrideWith(() => GroceryListNotifier(
            firestore: mockFirestore,
          )),
        ],
      );
      addTearDown(container.dispose);

      container.listen(groceryListProvider, (_, __) {});
      await Future<void>.delayed(Duration.zero);
      final state = container.read(groceryListProvider);
      expect(state.isLoading, isTrue);
      expect(state.hasValue, isFalse);
    });

    test('updateItem opdaterer kun de redigerbare felter', () async {
      when(() => mockAuth.authStateChanges()).thenAnswer((_) => const Stream.empty());

      final mockHouseholdsCollection = MockCollectionReference();
      final mockHouseholdDoc = MockDocumentReference();
      final mockGroceryCollection = MockCollectionReference();
      final mockItemDoc = MockDocumentReference();

      when(() => mockFirestore.collection('households')).thenReturn(mockHouseholdsCollection);
      when(() => mockHouseholdsCollection.doc(any())).thenReturn(mockHouseholdDoc);
      when(() => mockHouseholdDoc.collection('grocery_list')).thenReturn(mockGroceryCollection);
      when(() => mockGroceryCollection.doc('test-item-id')).thenReturn(mockItemDoc);
      final mockHistoryCollection = MockCollectionReference();
      final mockHistoryDoc = MockDocumentReference();
      when(() => mockHouseholdDoc.collection('item_history')).thenReturn(mockHistoryCollection);
      when(() => mockHistoryCollection.doc('letmælk')).thenReturn(mockHistoryDoc);
      final mockBatch = MockWriteBatch();
      when(() => mockFirestore.batch()).thenReturn(mockBatch);
      when(() => mockBatch.update(any(), any())).thenReturn(null);
      when(() => mockBatch.set(any(), any(), any())).thenReturn(null);
      when(() => mockBatch.commit()).thenAnswer((_) async {});

      final container = ProviderContainer(
        overrides: [
          householdProvider.overrideWith((ref) => HouseholdNotifier(
            firestore: mockFirestore,
            auth: mockAuth,
          )),
          groceryListProvider.overrideWith(() => GroceryListNotifier(
            firestore: mockFirestore,
          )),
        ],
      );
      addTearDown(container.dispose);

      container.read(householdProvider.notifier).state =
          HouseholdState(householdId: 'hh-123');

      await container.read(groceryListProvider.notifier).updateItem(
        'test-item-id',
        name: 'Letmælk',
        quantity: '2',
        unit: 'l',
        category: 'Mejeri',
      );

      // Kun de redigerbare felter må sendes – isChecked og sortOrder må ikke
      // overskrives, da en anden i husstanden kan have ændret dem imens.
      verify(() => mockBatch.update(mockItemDoc, {
            'name': 'Letmælk',
            'quantity': '2',
            'unit': 'l',
            'category': 'Mejeri',
          })).called(1);
      // ...og varen noteres i varehistorikken i samme batch.
      verify(() => mockBatch.set<Map<String, dynamic>>(mockHistoryDoc, any(), any())).called(1);
      verify(() => mockBatch.commit()).called(1);
    });

    test('updateItem gør ingenting når householdId er null', () async {
      when(() => mockAuth.authStateChanges()).thenAnswer((_) => const Stream.empty());

      final mockHouseholdsCollection = MockCollectionReference();
      final mockHouseholdDoc = MockDocumentReference();
      final mockGroceryCollection = MockCollectionReference();

      when(() => mockFirestore.collection('households')).thenReturn(mockHouseholdsCollection);
      when(() => mockHouseholdsCollection.doc(any())).thenReturn(mockHouseholdDoc);
      when(() => mockHouseholdDoc.collection('grocery_list')).thenReturn(mockGroceryCollection);

      final container = ProviderContainer(
        overrides: [
          householdProvider.overrideWith((ref) => HouseholdNotifier(
            firestore: mockFirestore,
            auth: mockAuth,
          )),
          groceryListProvider.overrideWith(() => GroceryListNotifier(
            firestore: mockFirestore,
          )),
        ],
      );
      addTearDown(container.dispose);

      await container.read(groceryListProvider.notifier).updateItem(
        'test-item-id',
        name: 'Mælk',
        quantity: '1',
        unit: null,
        category: 'Mejeri',
      );

      verifyNever(() => mockGroceryCollection.doc(any()));
    });
  });
}
