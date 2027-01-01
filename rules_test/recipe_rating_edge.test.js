// #32, kanttilfælde fundet i testrunden: collection group-lækager, rækkefølgen
// bedøm/del (også i samme batch), en anden enhed der har fjernet bedømmelsen,
// og en skaber der har forladt husstanden.
const { test, before, beforeEach, after, describe } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const { initializeTestEnvironment, assertFails, assertSucceeds } = require('@firebase/rules-unit-testing');
const {
  doc, getDoc, setDoc, updateDoc, collection, collectionGroup, getDocs, query, where,
  orderBy, limit, writeBatch, serverTimestamp, deleteField,
  getAggregateFromServer, count, average,
} = require('firebase/firestore');

let env;
const db = (uid) => env.authenticatedContext(uid, { email: `${uid}@example.com` }).firestore();
const rating = (uid, stars = 4) => ({
  uid, stars, createdAt: serverTimestamp(), updatedAt: serverTimestamp(),
});
const ratingRef = (d, recipe, uid) => doc(d, `recipes/${recipe}/ratings/${uid}`);
const recipe = (extra) => ({
  title: 'Ret', titleLower: 'ret', householdId: 'HH_A', createdBy: 'alice',
  visibility: 'household', createdAt: new Date('2026-01-01'), ...extra,
});
const admin = (fn) => env.withSecurityRulesDisabled((ctx) => fn(ctx.firestore()));
const seedRating = (recipeId, uid, stars = 3) => admin((s) => setDoc(ratingRef(s, recipeId, uid), {
  uid, stars, createdAt: new Date('2026-02-01'), updatedAt: new Date('2026-02-01'),
}));

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-skafferiet-recipe-rating-edge',
    firestore: { rules: fs.readFileSync(path.join(__dirname, '..', 'firestore.rules'), 'utf8') },
  });
});
after(async () => { await env.cleanup(); });
beforeEach(async () => {
  await env.clearFirestore();
  await admin(async (s) => {
    await setDoc(doc(s, 'households/HH_A'), { name: 'A', members: ['alice', 'bob'], admin: 'alice' });
    await setDoc(doc(s, 'households/HH_E'), { name: 'E', members: ['eve', 'liv'], admin: 'eve' });
    await setDoc(doc(s, 'users/alice'), { householdId: 'HH_A' });
    await setDoc(doc(s, 'users/bob'), { householdId: 'HH_A' });
    await setDoc(doc(s, 'users/eve'), { householdId: 'HH_E' });
    await setDoc(doc(s, 'users/liv'), { householdId: 'HH_E' });
    await setDoc(doc(s, 'recipes/priv'), recipe({}));
    await setDoc(doc(s, 'recipes/pub'), recipe({ visibility: 'public', authorName: 'Alice' }));
    // liv lavede dem i HH_A, men er flyttet til HH_E.
    await setDoc(doc(s, 'recipes/livpriv'), recipe({ createdBy: 'liv' }));
    await setDoc(doc(s, 'recipes/livpub'),
      recipe({ createdBy: 'liv', visibility: 'public', authorName: 'Liv' }));
  });
});

describe('collection group lækker ikke andres bedømmelser', () => {
  beforeEach(async () => {
    await seedRating('priv', 'bob', 1);
    await seedRating('pub', 'eve', 5);
  });
  const shapes = {
    'limit': (g) => query(g, limit(1)),
    'orderBy uid': (g) => query(g, orderBy('uid')),
    'orderBy stars': (g) => query(g, orderBy('stars'), limit(5)),
    'uid >= ""': (g) => query(g, where('uid', '>=', '')),
    'uid >= egen': (g) => query(g, where('uid', '>=', 'eve')),
    'uid != egen': (g) => query(g, where('uid', '!=', 'eve')),
    'uid in [egen, anden]': (g) => query(g, where('uid', 'in', ['eve', 'bob'])),
    'stars == 1': (g) => query(g, where('stars', '==', 1)),
  };
  for (const [name, shape] of Object.entries(shapes)) {
    test(`${name} afvises`, async () => {
      await assertFails(getDocs(shape(collectionGroup(db('eve'), 'ratings'))));
    });
  }
  test('aggregering på tværs afvises, egne kan tælles', async () => {
    const g = collectionGroup(db('eve'), 'ratings');
    const spec = { count: count(), average: average('stars') };
    await assertFails(getAggregateFromServer(g, spec));
    const own = await assertSucceeds(
      getAggregateFromServer(query(g, where('uid', '==', 'eve')), spec));
    assert.strictEqual(own.data().count, 1);
  });
});

describe('bedøm og del i samme batch', () => {
  const publish = { visibility: 'public', authorName: 'Alice' };

  test('ny bedømmelse + deling afvises, uanset rækkefølge', async () => {
    for (const ratingFirst of [true, false]) {
      const d = db('alice');
      const batch = writeBatch(d);
      if (ratingFirst) batch.set(ratingRef(d, 'priv', 'alice'), rating('alice', 5));
      batch.update(doc(d, 'recipes/priv'), publish);
      if (!ratingFirst) batch.set(ratingRef(d, 'priv', 'alice'), rating('alice', 5));
      await assertFails(batch.commit());
    }
  });

  test('ny delt opskrift + egen bedømmelse afvises', async () => {
    const d = db('alice');
    const batch = writeBatch(d);
    batch.set(doc(d, 'recipes/ny'), recipe({ ...publish, createdAt: serverTimestamp() }));
    batch.set(ratingRef(d, 'ny', 'alice'), rating('alice', 5));
    await assertFails(batch.commit());
  });

  test('efter stop med at dele kan skaberen bedømme, men ikke dele igen med den', async () => {
    const d = db('alice');
    await assertSucceeds(updateDoc(doc(d, 'recipes/pub'),
      { visibility: 'household', authorName: deleteField() }));
    await assertSucceeds(setDoc(ratingRef(d, 'pub', 'alice'), rating('alice', 5)));
    await assertFails(updateDoc(doc(d, 'recipes/pub'), publish));
  });

  test('et andet medlem med en bedømmelse kan rette en delt opskrift', async () => {
    await seedRating('pub', 'bob');
    await assertSucceeds(updateDoc(doc(db('bob'), 'recipes/pub'),
      { title: 'Ny titel', titleLower: 'ny titel', visibility: 'public' }));
  });
});

describe('skaberen har forladt husstanden', () => {
  test('kan hverken læse eller bedømme sin gamle private opskrift', async () => {
    await assertFails(setDoc(ratingRef(db('liv'), 'livpriv', 'liv'), rating('liv')));
    await assertFails(getDocs(collection(db('liv'), 'recipes/livpriv/ratings')));
  });
  test('kan ikke bedømme sin delte, og stop med at dele virker', async () => {
    await assertFails(setDoc(ratingRef(db('liv'), 'livpub', 'liv'), rating('liv')));
    await assertSucceeds(updateDoc(doc(db('liv'), 'recipes/livpub'),
      { visibility: 'household', authorName: deleteField() }));
    await assertFails(setDoc(ratingRef(db('liv'), 'livpub', 'liv'), rating('liv')));
  });
});

test('ændring af en bedømmelse, der er fjernet fra en anden enhed', async () => {
  // Reglerne afviser med permission-denied (ikke not-found), så det er den kode,
  // RatingService.setRating(exists: true) skal reagere på for at oprette den igen.
  const ref = ratingRef(db('eve'), 'pub', 'eve');
  const code = await updateDoc(ref, { stars: 2, updatedAt: serverTimestamp() })
    .then(() => 'ok', (e) => e.code);
  assert.strictEqual(code, 'permission-denied');
  await assertSucceeds(setDoc(ref, rating('eve', 2)));
  assert.strictEqual((await getDoc(ref)).data().stars, 2);
});
