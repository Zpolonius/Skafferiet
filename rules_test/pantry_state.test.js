// Madplanen trækkes fra Køleskabet (#83): loggen over dage og retter.
const { test, before, beforeEach, after, describe } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const { initializeTestEnvironment, assertFails, assertSucceeds } = require('@firebase/rules-unit-testing');
const { doc, getDoc, setDoc, deleteDoc } = require('firebase/firestore');

let env;
const db = (uid) => env.authenticatedContext(uid).firestore();
const at = (s, id = 'meals') => doc(s, `households/HH/pantry_state/${id}`);
const log = (extra = {}) => ({ through: '2026-01-04', meals: [], ...extra });

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-skafferiet-pantry-state',
    firestore: { rules: fs.readFileSync(path.join(__dirname, '..', 'firestore.rules'), 'utf8') },
  });
});
after(async () => { await env.cleanup(); });
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    await setDoc(doc(ctx.firestore(), 'households/HH'), { name: 'H', members: ['bob', 'alice'], admin: 'bob' });
  });
});

describe('pantry_state', () => {
  test('medlemmer kan læse (også før den findes), skrive og slette', async () => {
    await assertSucceeds(getDoc(at(db('alice'))));
    await assertSucceeds(setDoc(at(db('alice')), log()));
    await assertSucceeds(setDoc(at(db('bob')), log({ meals: Array(60).fill({ date: '2026-01-04' }) })));
    await assertSucceeds(deleteDoc(at(db('alice'))));
  });

  test('andre kan intet', async () => {
    for (const s of [db('eve'), env.unauthenticatedContext().firestore()]) {
      await assertFails(getDoc(at(s)));
      await assertFails(setDoc(at(s), log()));
      await assertFails(deleteDoc(at(s)));
    }
  });

  test('dagen må ikke ligge i fremtiden efter serverens ur', async () => {
    const day = (n) => new Date(Date.now() + n * 86400000).toISOString().slice(0, 10);
    const s = db('bob');
    await assertSucceeds(setDoc(at(s), log({ through: day(-1) })));
    // En telefon øst for UTC kan være en dag foran.
    await assertSucceeds(setDoc(at(s), log({ through: day(0) })));
    await assertFails(setDoc(at(s), log({ through: day(2) })));
    await assertFails(setDoc(at(s), log({ through: '2026-13-45' })));
  });

  test('afviser andre dokumenter og ugyldige felter', async () => {
    const s = db('bob');
    await assertFails(setDoc(at(s, 'andet'), log()));
    for (const extra of [
      { through: '4/1 2026' }, { through: 20260104 }, { meals: 'x' },
      { meals: Array(61).fill({}) }, { note: 'hej' },
    ]) await assertFails(setDoc(at(s), log(extra)));
  });
});
