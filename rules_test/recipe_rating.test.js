// #32: bedømmelser (1-5 stjerner) i recipes/{id}/ratings/{uid}.
//
// Testdata: Familien A (alice = skaber, bob = medlem), Eves hus (eve) og carol
// uden husstand. 'priv' er A's egen opskrift, 'pub' er delt, 'hid' er fjernet
// af en moderator, 'glob' er en global opskrift.
const { test, before, beforeEach, after, describe } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const { initializeTestEnvironment, assertFails, assertSucceeds } = require('@firebase/rules-unit-testing');
const {
  doc, getDoc, setDoc, updateDoc, deleteDoc, collection, collectionGroup, getDocs,
  query, where, writeBatch, serverTimestamp, getAggregateFromServer, count, average,
} = require('firebase/firestore');

let env;
const db = (uid) => env.authenticatedContext(uid, { email: `${uid}@example.com` }).firestore();
const anon = () => env.unauthenticatedContext().firestore();

// Det RatingService sender ved en ny bedømmelse.
const rating = (uid, stars = 4, extra = {}) => ({
  uid, stars, createdAt: serverTimestamp(), updatedAt: serverTimestamp(), ...extra,
});
const ratingRef = (d, recipe, uid) => doc(d, `recipes/${recipe}/ratings/${uid}`);

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-skafferiet-recipe-rating',
    firestore: { rules: fs.readFileSync(path.join(__dirname, '..', 'firestore.rules'), 'utf8') },
  });
});
after(async () => { await env.cleanup(); });

const recipe = (extra) => ({
  title: 'Ret', titleLower: 'ret', householdId: 'HH_A', createdBy: 'alice',
  visibility: 'household', createdAt: new Date('2026-01-01'), ...extra,
});

beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const s = ctx.firestore();
    await setDoc(doc(s, 'households/HH_A'), { name: 'A', members: ['alice', 'bob'], admin: 'alice' });
    await setDoc(doc(s, 'households/HH_E'), { name: 'E', members: ['eve'], admin: 'eve' });
    await setDoc(doc(s, 'users/alice'), { householdId: 'HH_A' });
    await setDoc(doc(s, 'users/bob'), { householdId: 'HH_A' });
    await setDoc(doc(s, 'users/eve'), { householdId: 'HH_E' });
    await setDoc(doc(s, 'users/carol'), {});
    await setDoc(doc(s, 'recipes/priv'), recipe({}));
    const old = recipe({});
    delete old.visibility; // ældre opskrift uden delingsfeltet
    await setDoc(doc(s, 'recipes/old'), old);
    await setDoc(doc(s, 'recipes/pub'), recipe({ visibility: 'public', authorName: 'Alice' }));
    await setDoc(doc(s, 'recipes/hid'), recipe({ visibility: 'hidden' }));
    await setDoc(doc(s, 'recipes/glob'), recipe({ householdId: null }));
  });
});

async function seedRating(recipeId, uid, stars = 3) {
  await env.withSecurityRulesDisabled(async (ctx) => {
    await setDoc(ratingRef(ctx.firestore(), recipeId, uid), {
      uid, stars, createdAt: new Date('2026-02-01'), updatedAt: new Date('2026-02-01'),
    });
  });
}

describe('bedømmelser: oprette og ændre', () => {
  test('alle der må læse en delt opskrift kan bedømme den, 1-5', async () => {
    for (const uid of ['bob', 'eve', 'carol']) {
      await assertSucceeds(setDoc(ratingRef(db(uid), 'pub', uid), rating(uid, 1)));
    }
    for (const stars of [1, 2, 3, 4, 5]) {
      await assertSucceeds(updateDoc(ratingRef(db('eve'), 'pub', 'eve'),
        { stars, updatedAt: serverTimestamp() }));
    }
  });

  test('husstanden (også skaberen) kan bedømme egne private opskrifter, også gamle', async () => {
    for (const r of ['priv', 'old']) {
      for (const uid of ['alice', 'bob']) {
        await assertSucceeds(setDoc(ratingRef(db(uid), r, uid), rating(uid, 5)));
      }
    }
  });

  test('en anden husstand kan ikke bedømme en privat eller skjult opskrift', async () => {
    for (const r of ['priv', 'old', 'hid']) {
      await assertFails(setDoc(ratingRef(db('eve'), r, 'eve'), rating('eve')));
      await assertFails(setDoc(ratingRef(db('carol'), r, 'carol'), rating('carol')));
    }
  });

  test('skaberen kan ikke bedømme sin egen delte, skjulte eller globale opskrift', async () => {
    for (const r of ['pub', 'hid', 'glob']) {
      await assertFails(setDoc(ratingRef(db('alice'), r, 'alice'), rating('alice', 5)));
    }
    // Husstandens øvrige medlemmer og andre kan godt.
    await assertSucceeds(setDoc(ratingRef(db('bob'), 'hid', 'bob'), rating('bob')));
    await assertSucceeds(setDoc(ratingRef(db('eve'), 'glob', 'eve'), rating('eve')));
    await seedRating('pub', 'alice');
    await assertFails(updateDoc(ratingRef(db('alice'), 'pub', 'alice'),
      { stars: 5, updatedAt: serverTimestamp() }));
  });

  test('kun i eget navn, og ikke uden login', async () => {
    await assertFails(setDoc(ratingRef(db('eve'), 'pub', 'bob'), rating('bob')));
    await assertFails(setDoc(ratingRef(db('eve'), 'pub', 'bob'), rating('eve')));
    await assertFails(setDoc(ratingRef(db('eve'), 'pub', 'eve'), rating('bob')));
    await assertFails(setDoc(ratingRef(anon(), 'pub', 'x'), rating('x')));
    await assertFails(setDoc(ratingRef(db('eve'), 'findesikke', 'eve'), rating('eve')));
  });

  test('stars skal være et heltal 1-5', async () => {
    for (const stars of [0, 6, -1, 4.5, '4', null, true]) {
      await assertFails(setDoc(ratingRef(db('eve'), 'pub', 'eve'), rating('eve', stars)));
    }
  });

  test('præcis de fire felter, med serverens tid', async () => {
    const ref = ratingRef(db('eve'), 'pub', 'eve');
    await assertFails(setDoc(ref, rating('eve', 4, { comment: 'Godt' })));
    await assertFails(setDoc(ref, { uid: 'eve', stars: 4, updatedAt: serverTimestamp() }));
    await assertFails(setDoc(ref, { uid: 'eve', stars: 4, createdAt: serverTimestamp() }));
    await assertFails(setDoc(ref, rating('eve', 4, { createdAt: new Date('2020-01-01') })));
    await assertFails(setDoc(ref, rating('eve', 4, { updatedAt: new Date('2020-01-01') })));
  });

  test('ved ændring bevares createdAt eller sættes til nu, aldrig andet', async () => {
    await seedRating('pub', 'eve');
    const ref = ratingRef(db('eve'), 'pub', 'eve');
    await assertSucceeds(updateDoc(ref, { stars: 2, updatedAt: serverTimestamp() }));
    // En offline-skrivning fra en enhed, der ikke kendte den gamle.
    await assertSucceeds(setDoc(ref, rating('eve', 5)));
    await assertFails(setDoc(ref, rating('eve', 5, { createdAt: new Date('2020-01-01') })));
    await assertFails(updateDoc(ref, { stars: 1 }));
    await assertFails(updateDoc(ref, { stars: 9, updatedAt: serverTimestamp() }));
  });
});

describe('bedømmelser: læse og aggregere', () => {
  beforeEach(async () => {
    await seedRating('pub', 'eve', 5);
    await seedRating('pub', 'bob', 2);
    await seedRating('priv', 'bob', 4);
  });
  const summary = (d, r) => getAggregateFromServer(collection(d, `recipes/${r}/ratings`),
    { count: count(), average: average('stars') });

  test('den der må læse opskriften kan hente, liste og aggregere', async () => {
    await assertSucceeds(getDoc(ratingRef(db('carol'), 'pub', 'eve')));
    await assertSucceeds(getDocs(collection(db('carol'), 'recipes/pub/ratings')));
    const s = await assertSucceeds(summary(db('carol'), 'pub'));
    assert.strictEqual(s.data().count, 2);
    assert.strictEqual(s.data().average, 3.5);
    await assertSucceeds(summary(db('alice'), 'priv'));
    // Eget dokument, der ikke findes endnu.
    await assertSucceeds(getDoc(ratingRef(db('carol'), 'pub', 'carol')));
  });

  test('en anden husstand kan hverken læse eller aggregere en privat opskrifts', async () => {
    await assertFails(getDoc(ratingRef(db('eve'), 'priv', 'bob')));
    await assertFails(getDoc(ratingRef(db('eve'), 'priv', 'eve')));
    await assertFails(getDocs(collection(db('eve'), 'recipes/priv/ratings')));
    await assertFails(summary(db('eve'), 'priv'));
    await assertFails(summary(db('carol'), 'priv'));
    await assertFails(summary(anon(), 'pub'));
  });

  test('er opskriften slettet, kan andre ikke læse dens bedømmelser', async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await deleteDoc(doc(ctx.firestore(), 'recipes/pub'));
    });
    await assertFails(getDoc(ratingRef(db('carol'), 'pub', 'eve')));
    await assertFails(summary(db('carol'), 'pub'));
  });
});

describe('bedømmelser: slette', () => {
  test('kun sin egen', async () => {
    await seedRating('pub', 'eve');
    await assertFails(deleteDoc(ratingRef(db('bob'), 'pub', 'eve')));
    await assertFails(deleteDoc(ratingRef(db('alice'), 'pub', 'eve')));
    await assertSucceeds(deleteDoc(ratingRef(db('eve'), 'pub', 'eve')));
  });

  test('også når den ikke findes, eller opskriften er slettet eller privat igen', async () => {
    await assertSucceeds(deleteDoc(ratingRef(db('eve'), 'pub', 'eve')));
    await seedRating('priv', 'eve');
    await seedRating('findesikke', 'eve');
    await assertSucceeds(deleteDoc(ratingRef(db('eve'), 'priv', 'eve')));
    await assertSucceeds(deleteDoc(ratingRef(db('eve'), 'findesikke', 'eve')));
  });
});

describe('bedøm-så-del er lukket', () => {
  const publish = (d, id) => updateDoc(doc(d, `recipes/${id}`),
    { visibility: 'public', authorName: 'Alice' });

  test('skaberen kan ikke dele, så længe egen bedømmelse findes', async () => {
    await assertSucceeds(setDoc(ratingRef(db('alice'), 'priv', 'alice'), rating('alice', 5)));
    await assertFails(publish(db('alice'), 'priv'));
  });

  test('sletning i samme batch tillader delingen, og andres bedømmelser bevares', async () => {
    await seedRating('priv', 'alice', 5);
    await seedRating('priv', 'bob', 2);
    const d = db('alice');
    const batch = writeBatch(d);
    batch.delete(ratingRef(d, 'priv', 'alice'));
    batch.update(doc(d, 'recipes/priv'), { visibility: 'public', authorName: 'Alice' });
    await assertSucceeds(batch.commit());
    const s = await getDocs(collection(d, 'recipes/priv/ratings'));
    assert.deepStrictEqual(s.docs.map((x) => x.id), ['bob']);
  });

  test('uden egen bedømmelse kan der deles, også med andres bedømmelser', async () => {
    await seedRating('priv', 'bob', 2);
    await assertSucceeds(publish(db('alice'), 'priv'));
  });

  test('en allerede delt opskrift kan redigeres, selv om der ligger en gammel bedømmelse', async () => {
    await seedRating('pub', 'alice', 5);
    await assertSucceeds(updateDoc(doc(db('alice'), 'recipes/pub'), { title: 'Ny', titleLower: 'ny' }));
    await assertSucceeds(updateDoc(doc(db('alice'), 'recipes/pub'), { visibility: 'household' }));
    await assertFails(publish(db('alice'), 'pub'));
  });

  test('en ny delt opskrift kan ikke oprettes oven på en egen bedømmelse', async () => {
    const data = recipe({ visibility: 'public', authorName: 'Alice', createdAt: serverTimestamp() });
    await seedRating('ny', 'alice', 5);
    await assertFails(setDoc(doc(db('alice'), 'recipes/ny'), data));
    await assertSucceeds(setDoc(doc(db('alice'), 'recipes/ny2'), data));
  });
});

describe('collection group (kontosletning)', () => {
  const mine = (uid) => query(collectionGroup(db(uid), 'ratings'), where('uid', '==', uid));

  beforeEach(async () => {
    await seedRating('pub', 'eve', 5);
    await seedRating('priv', 'eve', 4); // privat igen
    await seedRating('hid', 'eve', 3);
    await seedRating('slettet', 'eve', 2);
    await seedRating('pub', 'bob', 1);
  });

  test('man kan finde og slette alle sine egne, uanset opskriftens tilstand', async () => {
    const s = await assertSucceeds(getDocs(mine('eve')));
    assert.strictEqual(s.size, 4);
    const batch = writeBatch(s.docs[0].ref.firestore);
    s.docs.forEach((d) => batch.delete(d.ref));
    await assertSucceeds(batch.commit());
    assert.strictEqual((await getDocs(mine('eve'))).size, 0);
  });

  test('ufiltreret og andres uid afvises', async () => {
    await assertFails(getDocs(collectionGroup(db('eve'), 'ratings')));
    await assertFails(getDocs(query(collectionGroup(db('eve'), 'ratings'), where('uid', '==', 'bob'))));
    await assertFails(getDocs(query(collectionGroup(anon(), 'ratings'), where('uid', '==', 'eve'))));
  });
});
