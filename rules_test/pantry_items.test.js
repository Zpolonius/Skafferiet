// Køleskabet (#78): kun husstandens medlemmer, og kun felter appen kan læse.
const { test, before, beforeEach, after, describe } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const { initializeTestEnvironment, assertFails, assertSucceeds } = require('@firebase/rules-unit-testing');
const { doc, collection, getDoc, getDocs, setDoc, updateDoc, deleteDoc, deleteField } = require('firebase/firestore');

let env;
const db = (uid) => env.authenticatedContext(uid).firestore();
before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-skafferiet-pantry',
    firestore: { rules: fs.readFileSync(path.join(__dirname, '..', 'firestore.rules'), 'utf8') },
  });
});
after(async () => { await env.cleanup(); });

const milk = (extra = {}) => ({
  name: 'Mælk', quantity: '2', unit: 'l', category: 'Mejeri', createdAt: 1, updatedAt: 1, ...extra,
});
const at = (s, id) => doc(s, `households/HH/pantry_items/${id}`);

beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const s = ctx.firestore();
    await setDoc(doc(s, 'households/HH'), { name: 'H', members: ['bob', 'alice'], admin: 'bob' });
    await setDoc(doc(s, 'households/OTHER'), { name: 'O', members: ['eve'], admin: 'eve' });
    await setDoc(at(s, 'milk'), milk());
  });
});

describe('pantry_items', () => {
  test('medlemmer kan læse, oprette, rette og slette', async () => {
    await assertSucceeds(getDocs(collection(db('alice'), 'households/HH/pantry_items')));
    await assertSucceeds(setDoc(at(db('bob'), 'new'), milk({ unit: null })));
    await assertSucceeds(updateDoc(at(db('alice'), 'milk'), { quantity: '3', updatedAt: 2 }));
    await assertSucceeds(deleteDoc(at(db('alice'), 'milk')));
    // Fortryd: samme dokument oprettes igen.
    await assertSucceeds(setDoc(at(db('alice'), 'milk'), milk()));
  });

  test('andre husstande og ikke-loggede kan intet', async () => {
    for (const s of [db('eve'), env.unauthenticatedContext().firestore()]) {
      await assertFails(getDoc(at(s, 'milk')));
      await assertFails(getDocs(collection(s, 'households/HH/pantry_items')));
      await assertFails(setDoc(at(s, 'x'), milk()));
      await assertFails(updateDoc(at(s, 'milk'), { quantity: '9' }));
      await assertFails(deleteDoc(at(s, 'milk')));
    }
  });

  test('værdier på grænsen accepteres', async () => {
    await assertSucceeds(setDoc(at(db('bob'), 'max'), milk({
      name: 'æ'.repeat(80), quantity: '1'.repeat(10), unit: 'å'.repeat(20), category: 'ø'.repeat(40),
    })));
  });

  const bad = {
    'tomt navn': { name: '' },
    'for langt navn': { name: 'a'.repeat(81) },
    'tom mængde': { quantity: '' },
    'for lang mængde': { quantity: '1'.repeat(11) },
    'mængde som tal': { quantity: 2 },
    'for lang enhed': { unit: 'a'.repeat(21) },
    'enhed som tal': { unit: 1 },
    'tom kategori': { category: '' },
    'for lang kategori': { category: 'a'.repeat(41) },
    'createdAt som tekst': { createdAt: 'i dag' },
    'updatedAt som tekst': { updatedAt: 'i dag' },
    'ukendt felt': { note: 'hej' },
  };
  for (const [label, extra] of Object.entries(bad)) {
    test(`afviser ${label} ved oprettelse og rettelse`, async () => {
      await assertFails(setDoc(at(db('bob'), 'x'), milk(extra)));
      await assertFails(updateDoc(at(db('bob'), 'milk'), extra));
    });
  }

  // Appen viser "Varen findes ikke længere" for netop denne kode.
  test('at rette en slettet vare giver permission-denied', async () => {
    const error = await assertFails(updateDoc(at(db('bob'), 'gone'), { quantity: '2', updatedAt: 2 }));
    if (error.code !== 'permission-denied') throw new Error(error.code);
  });

  test('manglende felter afvises, og createdAt kan ikke ændres', async () => {
    await assertFails(setDoc(at(db('bob'), 'x'), { name: 'Mælk' }));
    await assertFails(updateDoc(at(db('bob'), 'milk'), { category: deleteField() }));
    await assertFails(updateDoc(at(db('bob'), 'milk'), { createdAt: 5 }));
  });
});
