// Tester sikkerhedsreglerne i ../firestore.rules mod Firestore-emulatoren.
//
// Kør:  cd rules_test && npm install && npm test
//
// Testdata: "Familien A" (alice = ejer, bob = medlem) og "Eves hus" (eve).
// carol har ingen husstand men har en invitation til Familien A.
// Eve spiller angriberen: hun må aldrig kunne se eller ændre Familien A's data.

const { test, before, beforeEach, after, describe } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const {
  initializeTestEnvironment,
  assertFails,
  assertSucceeds,
} = require('@firebase/rules-unit-testing');
const {
  doc, getDoc, setDoc, updateDoc, deleteDoc, collection, getDocs, query,
  where, or, orderBy, limit, writeBatch, arrayUnion, arrayRemove, deleteField, serverTimestamp,
  Timestamp, increment,
} = require('firebase/firestore');

let env;

const DAY_MS = 24 * 60 * 60 * 1000;
const VALID_CODE = 'ABCDEFGHJK';
const EXPIRED_CODE = 'ZZZZZZZZZZ';

function db(uid) {
  return env.authenticatedContext(uid, { email: `${uid}@example.com` }).firestore();
}

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-skafferiet',
    firestore: {
      rules: fs.readFileSync(path.join(__dirname, '..', 'firestore.rules'), 'utf8'),
    },
  });
});

after(async () => {
  await env.cleanup();
});

beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const s = ctx.firestore();
    await setDoc(doc(s, 'households/HH_A'), {
      name: 'Familien A', members: ['alice', 'bob'], admin: 'alice',
      adultsCount: 2, childrenCount: 2, preferences: [],
    });
    await setDoc(doc(s, 'households/HH_E'), {
      name: 'Eves hus', members: ['eve'], admin: 'eve',
    });
    await setDoc(doc(s, 'users/alice'), { householdId: 'HH_A', displayName: 'Alice', email: 'alice@example.com' });
    await setDoc(doc(s, 'users/bob'), { householdId: 'HH_A', displayName: 'Bob', email: 'bob@example.com' });
    await setDoc(doc(s, 'users/eve'), { householdId: 'HH_E', displayName: 'Eve', email: 'eve@example.com' });
    await setDoc(doc(s, 'users/carol'), { displayName: 'Carol', email: 'carol@example.com' });
    await setDoc(doc(s, 'recipes/r1'), {
      title: 'Lasagne', householdId: 'HH_A', createdBy: 'alice', calories: 500,
    });
    await setDoc(doc(s, 'recipes/global'), {
      title: 'Fælles ret', householdId: null, createdBy: 'admin', calories: 300,
    });
    await setDoc(doc(s, 'households/HH_A/grocery_list/g1'), { name: 'Mælk' });
    await setDoc(doc(s, 'invitations/inv1'), {
      fromHouseholdId: 'HH_A', fromHouseholdName: 'Familien A', fromUserName: 'Alice',
      toUserEmail: 'carol@example.com', status: 'pending',
    });
    await setDoc(doc(s, `join_codes/${VALID_CODE}`), {
      householdId: 'HH_A', createdBy: 'alice',
      expiresAt: Timestamp.fromMillis(Date.now() + DAY_MS),
    });
    await setDoc(doc(s, `join_codes/${EXPIRED_CODE}`), {
      householdId: 'HH_A', createdBy: 'alice',
      expiresAt: Timestamp.fromMillis(Date.now() - DAY_MS),
    });
  });
});

// ── Angreb der SKAL blokeres ──────────────────────────────────────────────────

describe('angreb: brugerprofiler', () => {
  test('eve kan ikke liste alle brugere (e-mails og husstands-ID)', async () => {
    await assertFails(getDocs(collection(db('eve'), 'users')));
  });

  test('eve kan ikke læse en fremmed brugers profil', async () => {
    await assertFails(getDoc(doc(db('eve'), 'users/alice')));
  });

  test('eve kan ikke pege sin profil på en fremmed husstand', async () => {
    await assertFails(updateDoc(doc(db('eve'), 'users/eve'), { householdId: 'HH_A' }));
  });

  test('ny bruger kan ikke oprette profil med fremmed husstand', async () => {
    await assertFails(setDoc(doc(db('mallory'), 'users/mallory'), { householdId: 'HH_A' }));
  });

  test('ukendte felter i profilen afvises', async () => {
    await assertFails(updateDoc(doc(db('alice'), 'users/alice'), { isAdmin: true }));
  });
});

describe('angreb: husstande', () => {
  test('eve kan ikke læse en fremmed husstand', async () => {
    await assertFails(getDoc(doc(db('eve'), 'households/HH_A')));
  });

  test('eve kan ikke melde sig ind uden bevis', async () => {
    await assertFails(updateDoc(doc(db('eve'), 'households/HH_A'), {
      members: arrayUnion('eve'),
    }));
  });

  test('eve kan ikke melde sig ind med en opdigtet kode', async () => {
    await assertFails(updateDoc(doc(db('eve'), 'households/HH_A'), {
      members: arrayUnion('eve'), joinedWith: { type: 'code', id: 'QQQQQQQQQQ' },
    }));
  });

  test('eve kan ikke melde sig ind med en udløbet kode', async () => {
    await assertFails(updateDoc(doc(db('eve'), 'households/HH_A'), {
      members: arrayUnion('eve'), joinedWith: { type: 'code', id: EXPIRED_CODE },
    }));
  });

  test('eve kan ikke bruge carols invitation', async () => {
    await assertFails(updateDoc(doc(db('eve'), 'households/HH_A'), {
      members: arrayUnion('eve'), joinedWith: { type: 'invite', id: 'inv1' },
    }));
  });

  test('eve kan ikke bruge en gyldig kode til at tilføje andre end sig selv', async () => {
    await assertFails(updateDoc(doc(db('eve'), 'households/HH_A'), {
      members: arrayUnion('eve', 'mallory'), joinedWith: { type: 'code', id: VALID_CODE },
    }));
  });

  test('eve kan ikke tage ejerskab samtidig med at hun melder sig ind', async () => {
    await assertFails(updateDoc(doc(db('eve'), 'households/HH_A'), {
      members: arrayUnion('eve'), admin: 'eve', joinedWith: { type: 'code', id: VALID_CODE },
    }));
  });

  test('bob (ikke ejer) kan ikke gøre sig selv til ejer', async () => {
    await assertFails(updateDoc(doc(db('bob'), 'households/HH_A'), { admin: 'bob' }));
  });

  test('bob (ikke ejer) kan ikke smide alice ud', async () => {
    await assertFails(updateDoc(doc(db('bob'), 'households/HH_A'), {
      members: arrayRemove('alice'),
    }));
  });

  test('bob (ikke ejer) kan ikke slette husstanden', async () => {
    await assertFails(deleteDoc(doc(db('bob'), 'households/HH_A')));
  });

  test('ejeren kan ikke tilføje andre brugere uden deres samtykke', async () => {
    await assertFails(updateDoc(doc(db('alice'), 'households/HH_A'), {
      members: arrayUnion('eve'),
    }));
  });

  test('ejeren kan ikke forlade husstanden uden at give ejerskabet videre', async () => {
    await assertFails(updateDoc(doc(db('alice'), 'households/HH_A'), {
      members: arrayRemove('alice'),
    }));
  });

  test('man kan ikke oprette en husstand med andre medlemmer end sig selv', async () => {
    await assertFails(setDoc(doc(db('eve'), 'households/HH_NEW'), {
      name: 'Fælde', members: ['eve', 'alice'], admin: 'eve',
    }));
  });

  test('husstandsnavn over 100 tegn afvises', async () => {
    await assertFails(updateDoc(doc(db('alice'), 'households/HH_A'), {
      name: 'x'.repeat(101),
    }));
  });

  test('eve kan ikke læse Familien A\'s indkøbsliste', async () => {
    await assertFails(getDocs(collection(db('eve'), 'households/HH_A/grocery_list')));
  });
});

describe('angreb: opskrifter', () => {
  test('eve kan ikke hente Familien A\'s opskrifter', async () => {
    await assertFails(getDocs(query(
      collection(db('eve'), 'recipes'), where('householdId', '==', 'HH_A'),
    )));
  });

  test('eve kan ikke publicere en "global" opskrift alle brugere ser', async () => {
    await assertFails(setDoc(doc(db('eve'), 'recipes/spam'), {
      title: 'Spam', householdId: null, createdBy: 'eve', calories: 1,
    }));
  });

  test('bob kan ikke overtage alice\'s opskrift ved at skifte createdBy', async () => {
    await assertFails(updateDoc(doc(db('bob'), 'recipes/r1'), { createdBy: 'bob' }));
  });

  test('bob kan ikke flytte en opskrift til en anden husstand', async () => {
    await assertFails(updateDoc(doc(db('bob'), 'recipes/r1'), { householdId: 'HH_E' }));
  });

  test('et tidligere medlem kan ikke længere læse opskrifterne', async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await updateDoc(doc(ctx.firestore(), 'households/HH_A'), { members: ['alice'] });
    });
    // bob's profil peger stadig på HH_A, men han er ikke medlem længere.
    await assertFails(getDoc(doc(db('bob'), 'recipes/r1')));
  });
});

describe('angreb: invitationer og koder', () => {
  test('carol kan ikke ændre andet end status på sin invitation', async () => {
    await assertFails(updateDoc(doc(db('carol'), 'invitations/inv1'), {
      status: 'accepted', fromHouseholdId: 'HH_E',
    }));
  });

  test('en afvist invitation kan ikke genbruges', async () => {
    await assertSucceeds(updateDoc(doc(db('carol'), 'invitations/inv1'), { status: 'declined' }));
    await assertFails(updateDoc(doc(db('carol'), 'invitations/inv1'), { status: 'accepted' }));
  });

  test('eve kan ikke lave invitationer på vegne af Familien A', async () => {
    await assertFails(setDoc(doc(db('eve'), 'invitations/x'), {
      fromHouseholdId: 'HH_A', toUserEmail: 'mallory@example.com', status: 'pending',
    }));
  });

  test('eve kan ikke lave en invitationskode til Familien A', async () => {
    await assertFails(setDoc(doc(db('eve'), 'join_codes/EEEEEEEEEE'), {
      householdId: 'HH_A', createdBy: 'eve',
      expiresAt: Timestamp.fromMillis(Date.now() + DAY_MS),
    }));
  });

  test('ingen kan liste alle invitationskoder', async () => {
    await assertFails(getDocs(collection(db('eve'), 'join_codes')));
  });

  test('en kode kan ikke gøres gyldig i mere end 8 dage', async () => {
    await assertFails(setDoc(doc(db('alice'), 'join_codes/LLLLLLLLLL'), {
      householdId: 'HH_A', createdBy: 'alice',
      expiresAt: Timestamp.fromMillis(Date.now() + 30 * DAY_MS),
    }));
  });

  test('en kode med forkert format afvises (for kort til at være sikker)', async () => {
    await assertFails(setDoc(doc(db('alice'), 'join_codes/ABC'), {
      householdId: 'HH_A', createdBy: 'alice',
      expiresAt: Timestamp.fromMillis(Date.now() + DAY_MS),
    }));
  });
});

// ── Normale handlinger der SKAL virke ─────────────────────────────────────────

describe('normal brug', () => {
  test('alice kan læse sin egen og bob\'s profil (samme husstand)', async () => {
    await assertSucceeds(getDoc(doc(db('alice'), 'users/alice')));
    await assertSucceeds(getDoc(doc(db('alice'), 'users/bob')));
  });

  test('en ny bruger kan læse sin egen (endnu ikke oprettede) profil', async () => {
    await assertSucceeds(getDoc(doc(db('newbie'), 'users/newbie')));
  });

  test('alice kan opdatere sit profilbillede', async () => {
    await assertSucceeds(setDoc(doc(db('alice'), 'users/alice'),
      { photoURL: 'https://example.com/a.jpg' }, { merge: true }));
  });

  test('profilbillede kan opdateres selvom brugeren er fjernet fra husstanden', async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await updateDoc(doc(ctx.firestore(), 'households/HH_A'), { members: ['alice'] });
    });
    await assertSucceeds(updateDoc(doc(db('bob'), 'users/bob'), { photoURL: 'x' }));
  });

  test('ny bruger opretter husstand og peger sin profil på den', async () => {
    const s = db('newbie');
    await assertSucceeds(setDoc(doc(s, 'users/newbie'), {
      displayName: 'Ny', email: 'newbie@example.com', hasCompletedOnboarding: false,
    }, { merge: true }));
    await assertSucceeds(setDoc(doc(s, 'households/SK-NEWBIE1'), {
      name: 'Nyt Skafferi', members: ['newbie'], admin: 'newbie',
      adultsCount: 2, childrenCount: 2, preferences: [], createdAt: serverTimestamp(),
    }));
    await assertSucceeds(setDoc(doc(s, 'users/newbie'), { householdId: 'SK-NEWBIE1' }, { merge: true }));
  });

  test('medlemmer kan læse husstanden og ændre navn og præferencer', async () => {
    await assertSucceeds(getDoc(doc(db('bob'), 'households/HH_A')));
    await assertSucceeds(updateDoc(doc(db('bob'), 'households/HH_A'), { name: 'Nyt navn' }));
    await assertSucceeds(setDoc(doc(db('bob'), 'households/HH_A'), {
      name: 'Familien A', adultsCount: 3, childrenCount: 1, preferences: ['Grønt & Sundt'],
    }, { merge: true }));
  });

  test('bob kan forlade husstanden', async () => {
    const s = db('bob');
    const batch = writeBatch(s);
    batch.update(doc(s, 'households/HH_A'), { members: arrayRemove('bob') });
    batch.update(doc(s, 'users/bob'), { householdId: deleteField() });
    await assertSucceeds(batch.commit());
  });

  test('alice (ejer) kan forlade husstanden ved at give ejerskabet til bob', async () => {
    await assertSucceeds(updateDoc(doc(db('alice'), 'households/HH_A'), {
      members: arrayRemove('alice'), admin: 'bob',
    }));
  });

  test('alice (ejer) kan fjerne bob', async () => {
    await assertSucceeds(updateDoc(doc(db('alice'), 'households/HH_A'), {
      members: arrayRemove('bob'),
    }));
  });

  test('carol accepterer sin invitation (ét samlet batch)', async () => {
    const s = db('carol');
    const batch = writeBatch(s);
    batch.update(doc(s, 'households/HH_A'), {
      members: arrayUnion('carol'), joinedWith: { type: 'invite', id: 'inv1' },
    });
    batch.set(doc(s, 'users/carol'), { householdId: 'HH_A' }, { merge: true });
    batch.update(doc(s, 'invitations/inv1'), { status: 'accepted' });
    await assertSucceeds(batch.commit());
    await assertSucceeds(getDocs(collection(s, 'households/HH_A/grocery_list')));
  });

  test('carol melder sig ind med en gyldig kode', async () => {
    const s = db('carol');
    await assertSucceeds(getDoc(doc(s, `join_codes/${VALID_CODE}`)));
    const batch = writeBatch(s);
    batch.update(doc(s, 'households/HH_A'), {
      members: arrayUnion('carol'), joinedWith: { type: 'code', id: VALID_CODE },
    });
    batch.set(doc(s, 'users/carol'), { householdId: 'HH_A' }, { merge: true });
    await assertSucceeds(batch.commit());
  });

  test('eve skifter fra sin egen husstand til Familien A med en kode', async () => {
    const s = db('eve');
    const batch = writeBatch(s);
    // Eve er eneste medlem, så husstanden står tom tilbage.
    batch.update(doc(s, 'households/HH_E'), { members: arrayRemove('eve') });
    batch.update(doc(s, 'households/HH_A'), {
      members: arrayUnion('eve'), joinedWith: { type: 'code', id: VALID_CODE },
    });
    batch.set(doc(s, 'users/eve'), { householdId: 'HH_A' }, { merge: true });
    await assertSucceeds(batch.commit());
  });

  test('alice kan lave en invitationskode', async () => {
    await assertSucceeds(setDoc(doc(db('alice'), 'join_codes/MNPQRSTUVW'), {
      householdId: 'HH_A', createdBy: 'alice', createdAt: serverTimestamp(),
      expiresAt: Timestamp.fromMillis(Date.now() + 7 * DAY_MS),
    }));
  });

  test('alice kan sende og carol kan se en invitation', async () => {
    await assertSucceeds(setDoc(doc(db('alice'), 'invitations/inv2'), {
      fromHouseholdId: 'HH_A', fromHouseholdName: 'Familien A', fromUserName: 'Alice',
      toUserEmail: 'carol@example.com', status: 'pending', createdAt: serverTimestamp(),
    }));
    await assertSucceeds(getDocs(query(
      collection(db('carol'), 'invitations'),
      where('toUserEmail', '==', 'carol@example.com'),
      where('status', '==', 'pending'),
    )));
  });

  test('alice henter husstandens + globale opskrifter (appens forespørgsel)', async () => {
    await assertSucceeds(getDocs(query(
      collection(db('alice'), 'recipes'),
      or(where('householdId', '==', 'HH_A'), where('householdId', '==', null)),
    )));
  });

  test('alice opretter, bob redigerer og alice sletter en opskrift', async () => {
    await assertSucceeds(setDoc(doc(db('alice'), 'recipes/r2'), {
      title: 'Suppe', householdId: 'HH_A', createdBy: 'alice', calories: 200,
      createdAt: serverTimestamp(),
    }));
    await assertSucceeds(updateDoc(doc(db('bob'), 'recipes/r2'), { title: 'Bedre suppe' }));
    await assertFails(deleteDoc(doc(db('bob'), 'recipes/r2')));
    await assertSucceeds(deleteDoc(doc(db('alice'), 'recipes/r2')));
  });

  describe('opskrifters fremgangsmåde (instructions)', () => {
    const recipe = (extra) => ({
      title: 'Suppe', householdId: 'HH_A', createdBy: 'alice', calories: 200,
      createdAt: serverTimestamp(), ...extra,
    });
    const steps = (n) => Array.from({ length: n }, (_, i) => `Trin ${i + 1}`);

    test('højst 50 trin ved oprettelse', async () => {
      await assertSucceeds(setDoc(doc(db('alice'), 'recipes/s50'), recipe({ instructions: steps(50) })));
      await assertSucceeds(setDoc(doc(db('alice'), 'recipes/s0'), recipe({ instructions: [] })));
      await assertFails(setDoc(doc(db('alice'), 'recipes/s51'), recipe({ instructions: steps(51) })));
    });

    test('instructions skal være en liste', async () => {
      await assertFails(setDoc(doc(db('alice'), 'recipes/sx'), recipe({ instructions: 'Rør rundt' })));
      await assertFails(setDoc(doc(db('alice'), 'recipes/sy'), recipe({ instructions: { a: 'b' } })));
      await assertFails(setDoc(doc(db('alice'), 'recipes/sz'), recipe({ instructions: null })));
    });

    test('opskrifter uden feltet (gamle) kan stadig oprettes og rettes', async () => {
      await assertSucceeds(setDoc(doc(db('alice'), 'recipes/old'), recipe({})));
      await assertSucceeds(updateDoc(doc(db('bob'), 'recipes/old'), { title: 'Ny titel' }));
    });

    test('højst 50 trin ved opdatering', async () => {
      await assertSucceeds(setDoc(doc(db('alice'), 'recipes/upd'), recipe({ instructions: steps(2) })));
      await assertSucceeds(updateDoc(doc(db('bob'), 'recipes/upd'), { instructions: steps(50) }));
      await assertFails(updateDoc(doc(db('bob'), 'recipes/upd'), { instructions: steps(51) }));
      await assertFails(updateDoc(doc(db('bob'), 'recipes/upd'), { instructions: 'tekst' }));
    });
  });

  test('medlemmer kan bruge indkøbslisten', async () => {
    await assertSucceeds(setDoc(doc(db('bob'), 'households/HH_A/grocery_list/g2'), { name: 'Brød' }));
    await assertSucceeds(getDocs(collection(db('alice'), 'households/HH_A/grocery_list')));
  });
});

// ── Slet konto ────────────────────────────────────────────────────────────────
// Samme forespørgsler i samme rækkefølge som AccountDeletionService i appen.

async function deleteMatching(s, q) {
  const snap = await getDocs(q);
  for (const d of snap.docs) await deleteDoc(d.ref);
}

describe('slet konto', () => {
  async function seedEvesHousehold() {
    await env.withSecurityRulesDisabled(async (ctx) => {
      const s = ctx.firestore();
      await setDoc(doc(s, 'households/HH_E/grocery_list/e1'), { name: 'Æg' });
      await setDoc(doc(s, 'households/HH_E/meal_plans/2026-09-28'), { days: {} });
      await setDoc(doc(s, 'households/HH_E/recurring_items/m1'), { name: 'Mælk' });
      await setDoc(doc(s, 'households/HH_E/item_history/mælk'), { name: 'Mælk' });
      await setDoc(doc(s, 'households/HH_E/pantry_items/p1'), { name: 'Mælk' });
      await setDoc(doc(s, 'households/HH_E/pantry_state/meals'), { through: '2027-01-01', meals: [] });
      await setDoc(doc(s, 'households/HH_E/board_notes/n1'), {
        type: 'text', authorId: 'zed', createdAt: 1, isPinned: false, text: 'Hej',
      });
      await setDoc(doc(s, 'recipes/eveR'), { title: 'Eves ret', householdId: 'HH_E', createdBy: 'eve' });
      // Lavet af et tidligere medlem, der har forladt husstanden.
      await setDoc(doc(s, 'recipes/zedR'), { title: 'Zeds ret', householdId: 'HH_E', createdBy: 'zed' });
      await setDoc(doc(s, 'invitations/fromEve'), {
        fromHouseholdId: 'HH_E', fromUid: 'eve', toUserEmail: 'x@example.com', status: 'pending',
      });
      await setDoc(doc(s, 'invitations/toEve'), {
        fromHouseholdId: 'HH_A', fromUid: 'alice', toUserEmail: 'eve@example.com', status: 'declined',
      });
    });
  }

  test('eneste medlem (ejer) kan slette hele husstanden og sin profil', async () => {
    await seedEvesHousehold();
    const s = db('eve');
    await assertSucceeds(getDoc(doc(s, 'users/eve')));
    await assertSucceeds(getDoc(doc(s, 'households/HH_E')));
    await assertSucceeds(deleteMatching(s, query(collection(s, 'invitations'),
      where('fromHouseholdId', '==', 'HH_E'), where('fromUid', '==', 'eve'))));
    await assertSucceeds(deleteMatching(s, collection(s, 'households/HH_E/grocery_list')));
    await assertSucceeds(deleteMatching(s, collection(s, 'households/HH_E/meal_plans')));
    await assertSucceeds(deleteMatching(s, collection(s, 'households/HH_E/recurring_items')));
    await assertSucceeds(deleteMatching(s, collection(s, 'households/HH_E/item_history')));
    await assertSucceeds(deleteMatching(s, collection(s, 'households/HH_E/pantry_items')));
    await assertSucceeds(deleteMatching(s, collection(s, 'households/HH_E/pantry_state')));
    await assertSucceeds(deleteMatching(s, collection(s, 'households/HH_E/board_notes')));
    await assertSucceeds(deleteMatching(s, query(collection(s, 'recipes'),
      where('householdId', '==', 'HH_E'))));
    await assertSucceeds(deleteMatching(s, query(collection(s, 'invitations'),
      where('fromHouseholdId', '==', 'HH_E'))));
    await assertSucceeds(deleteMatching(s, query(collection(s, 'join_codes'),
      where('householdId', '==', 'HH_E'))));
    await assertSucceeds(deleteDoc(doc(s, 'households/HH_E')));
    await assertSucceeds(deleteMatching(s, query(collection(s, 'invitations'),
      where('toUserEmail', '==', 'eve@example.com'))));
    await assertSucceeds(deleteDoc(doc(s, 'users/eve')));

    await env.withSecurityRulesDisabled(async (ctx) => {
      const left = await getDocs(query(collection(ctx.firestore(), 'recipes'),
        where('householdId', '==', 'HH_E')));
      if (!left.empty) throw new Error('Opskrifter blev ikke slettet');
    });
  });

  test('medlem med andre i husstanden melder sig ud og sletter sine invitationer', async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await setDoc(doc(ctx.firestore(), 'invitations/fromBob'), {
        fromHouseholdId: 'HH_A', fromUid: 'bob', toUserEmail: 'y@example.com', status: 'pending',
      });
    });
    const s = db('bob');
    await assertSucceeds(deleteMatching(s, query(collection(s, 'invitations'),
      where('fromHouseholdId', '==', 'HH_A'), where('fromUid', '==', 'bob'))));
    await assertSucceeds(deleteMatching(s, query(collection(s, 'join_codes'),
      where('householdId', '==', 'HH_A'), where('createdBy', '==', 'bob'))));
    await assertSucceeds(updateDoc(doc(s, 'households/HH_A'), { members: arrayRemove('bob') }));
    await assertSucceeds(deleteMatching(s, query(collection(s, 'invitations'),
      where('toUserEmail', '==', 'bob@example.com'))));
    await assertSucceeds(deleteDoc(doc(s, 'users/bob')));
  });

  test('eve kan ikke slette Familien A\'s opskrifter, selvom hun er ejer af sin egen husstand', async () => {
    await assertFails(deleteDoc(doc(db('eve'), 'recipes/r1')));
  });

  test('bob (ikke ejer) kan ikke slette alice\'s opskrift', async () => {
    await assertFails(deleteDoc(doc(db('bob'), 'recipes/r1')));
  });

  test('ejeren alice kan slette en opskrift et tidligere medlem har lavet', async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await setDoc(doc(ctx.firestore(), 'recipes/oldR'), { title: 'Gammel', householdId: 'HH_A', createdBy: 'zed' });
    });
    await assertSucceeds(deleteDoc(doc(db('alice'), 'recipes/oldR')));
  });

  test('eve kan ikke slette en invitation til carol fra en anden husstand', async () => {
    await assertFails(deleteDoc(doc(db('eve'), 'invitations/inv1')));
  });

  test('carol kan slette en invitation til hende selv', async () => {
    await assertSucceeds(deleteDoc(doc(db('carol'), 'invitations/inv1')));
  });

  test('man kan ikke sende en invitation i en andens navn (fromUid)', async () => {
    await assertFails(setDoc(doc(db('bob'), 'invitations/fake'), {
      fromHouseholdId: 'HH_A', fromUid: 'alice', toUserEmail: 'z@example.com', status: 'pending',
    }));
    await assertSucceeds(setDoc(doc(db('bob'), 'invitations/real'), {
      fromHouseholdId: 'HH_A', fromUid: 'bob', toUserEmail: 'z@example.com', status: 'pending',
    }));
  });

  test('man kan ikke slette en andens profil', async () => {
    await assertFails(deleteDoc(doc(db('eve'), 'users/alice')));
  });
});

// ── Husstand & deling ─────────────────────────────────────────────────────────
// Spejler forespørgslerne i HouseholdNotifier (household_provider.dart).

describe('husstand & deling', () => {
  // Det appen skriver, når nogen får en ny, tom husstand (_addFreshHouseholdToBatch).
  function addFreshHousehold(s, batch, uid, id) {
    batch.set(doc(s, `households/${id}`), {
      name: 'Mit Skafferi', members: [uid], admin: uid,
      adultsCount: 2, childrenCount: 2, preferences: [], createdAt: serverTimestamp(),
    });
    batch.set(doc(s, `users/${uid}`), { householdId: id }, { merge: true });
  }

  async function aliceRemovesBob() {
    const s = db('alice');
    const codes = await getDocs(query(collection(s, 'join_codes'), where('householdId', '==', 'HH_A')));
    const batch = writeBatch(s);
    batch.update(doc(s, 'households/HH_A'), { members: arrayRemove('bob') });
    codes.forEach((c) => batch.delete(c.ref));
    await batch.commit();
  }

  test('bob forlader husstanden og får en ny i samme batch', async () => {
    const s = db('bob');
    const batch = writeBatch(s);
    batch.update(doc(s, 'households/HH_A'), { members: arrayRemove('bob') });
    addFreshHousehold(s, batch, 'bob', 'SK-BOBNY');
    await assertSucceeds(batch.commit());
    await assertSucceeds(getDoc(doc(s, 'households/SK-BOBNY')));
    await assertFails(getDoc(doc(s, 'households/HH_A')));
  });

  test('alice (ejer) forlader husstanden, giver ejerskabet til bob og får en ny', async () => {
    const s = db('alice');
    const batch = writeBatch(s);
    batch.update(doc(s, 'households/HH_A'), { members: arrayRemove('alice'), admin: 'bob' });
    addFreshHousehold(s, batch, 'alice', 'SK-ALICENY');
    await assertSucceeds(batch.commit());
  });

  test('alice fjerner bob og sletter alle koder i samme batch', async () => {
    await assertSucceeds(aliceRemovesBob());
    await env.withSecurityRulesDisabled(async (ctx) => {
      const left = await getDocs(collection(ctx.firestore(), 'join_codes'));
      if (!left.empty) throw new Error('Koderne blev ikke slettet');
    });
  });

  test('bob kan ikke komme ind igen med en kode, han havde gemt', async () => {
    await aliceRemovesBob();
    await assertFails(updateDoc(doc(db('bob'), 'households/HH_A'), {
      members: arrayUnion('bob'), joinedWith: { type: 'code', id: VALID_CODE },
    }));
  });

  test('den fjernede bob mister adgang, men kan starte forfra i en ny husstand', async () => {
    await aliceRemovesBob();
    const s = db('bob');
    // Det er den fejl, appen reagerer på.
    await assertFails(getDoc(doc(s, 'households/HH_A')));
    // Bobs profil peger stadig på HH_A; den nye husstand + ny pegepind i ét batch.
    const batch = writeBatch(s);
    addFreshHousehold(s, batch, 'bob', 'SK-BOBNY');
    await assertSucceeds(batch.commit());
  });

  test('bob (ikke ejer) kan ikke fjerne alice', async () => {
    await assertFails(updateDoc(doc(db('bob'), 'households/HH_A'), {
      members: arrayRemove('alice'),
    }));
  });

  test('eve kan ikke liste Familien A\'s invitationskoder', async () => {
    const s = db('eve');
    await assertFails(getDocs(query(collection(s, 'join_codes'), where('householdId', '==', 'HH_A'))));
  });

  test('medlemmer ser husstandens ubesvarede invitationer — eve gør ikke', async () => {
    const q = (s, hh) => query(collection(s, 'invitations'),
      where('fromHouseholdId', '==', hh), where('status', '==', 'pending'));
    await assertSucceeds(getDocs(q(db('bob'), 'HH_A')));
    await assertFails(getDocs(q(db('eve'), 'HH_A')));
  });

  test('tjek for dobbelt-invitation (appens forespørgsel) er tilladt for medlemmer', async () => {
    const s = db('bob');
    await assertSucceeds(getDocs(query(collection(s, 'invitations'),
      where('fromHouseholdId', '==', 'HH_A'),
      where('toUserEmail', '==', 'carol@example.com'),
      where('status', '==', 'pending'),
      limit(1))));
  });

  test('et medlem kan annullere en invitation — eve kan ikke', async () => {
    await assertFails(deleteDoc(doc(db('eve'), 'invitations/inv1')));
    await assertSucceeds(deleteDoc(doc(db('bob'), 'invitations/inv1')));
  });

  test('alice kan skifte navn, men ikke til over 100 tegn', async () => {
    await assertSucceeds(updateDoc(doc(db('alice'), 'users/alice'), { displayName: 'Alice A.' }));
    await assertFails(updateDoc(doc(db('alice'), 'users/alice'), { displayName: 'x'.repeat(101) }));
  });

  test('præferencer: antal over 50 afvises', async () => {
    await assertFails(updateDoc(doc(db('bob'), 'households/HH_A'), { adultsCount: 51 }));
    await assertSucceeds(updateDoc(doc(db('bob'), 'households/HH_A'), {
      adultsCount: 1, childrenCount: 0, preferences: ['Budgetvenligt'],
    }));
  });
});
// ── Fast genkøb (fra main, #13) mod de strammere husstandsregler ──────────────
// Spejler RecurringItemsRepository.setShoppingWeekday og create.

describe('fast genkøb', () => {
  const item = (uid) => ({
    name: 'Mælk', quantity: '2', unit: 'l', category: 'Mejeri',
    frequency: 'weekly', intervalWeeks: 1, nextDate: '2026-10-05',
    createdBy: uid, createdAt: Date.now(),
  });

  test('et medlem sætter indkøbsdag og flytter varernes datoer i ét batch', async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await setDoc(doc(ctx.firestore(), 'households/HH_A/recurring_items/r1'), item('alice'));
    });
    const s = db('bob');
    const batch = writeBatch(s);
    batch.update(doc(s, 'households/HH_A'), { shoppingWeekday: 4 });
    batch.update(doc(s, 'households/HH_A/recurring_items/r1'), { nextDate: '2026-10-08' });
    await assertSucceeds(batch.commit());
  });

  test('ugyldig indkøbsdag afvises', async () => {
    await assertFails(updateDoc(doc(db('bob'), 'households/HH_A'), { shoppingWeekday: 8 }));
    await assertFails(updateDoc(doc(db('bob'), 'households/HH_A'), { shoppingWeekday: 'mandag' }));
  });

  test('eve kan ikke sætte Familien A\'s indkøbsdag', async () => {
    await assertFails(updateDoc(doc(db('eve'), 'households/HH_A'), { shoppingWeekday: 2 }));
  });

  // ── Madplanens startdag (#37): mealPlanStartWeekday ──
  test('madplanens startdag: 1–7 og null accepteres ved medlemsopdatering', async () => {
    for (const v of [1, 4, 7, null]) {
      await assertSucceeds(updateDoc(doc(db('bob'), 'households/HH_A'), { mealPlanStartWeekday: v }));
    }
  });

  test('madplanens startdag: 0, 8, tekst og kommatal afvises', async () => {
    for (const v of [0, 8, -1, 'søndag', '7', 7.5, true]) {
      await assertFails(updateDoc(doc(db('bob'), 'households/HH_A'), { mealPlanStartWeekday: v }));
    }
  });

  test('madplanens startdag: et ikke-medlem kan ikke sætte den', async () => {
    await assertFails(updateDoc(doc(db('eve'), 'households/HH_A'), { mealPlanStartWeekday: 7 }));
    await assertFails(updateDoc(doc(db('carol'), 'households/HH_A'), { mealPlanStartWeekday: 7 }));
  });

  test('madplanens startdag: en ny husstand kan oprettes med eller uden den', async () => {
    await assertSucceeds(setDoc(doc(db('carol'), 'households/SK-CAROL2'), {
      name: 'Carols', members: ['carol'], admin: 'carol', mealPlanStartWeekday: 7,
    }));
    await assertSucceeds(setDoc(doc(db('carol'), 'households/SK-CAROL3'), {
      name: 'Carols', members: ['carol'], admin: 'carol',
    }));
    await assertSucceeds(setDoc(doc(db('carol'), 'households/SK-CAROL4'), {
      name: 'Carols', members: ['carol'], admin: 'carol', mealPlanStartWeekday: null,
    }));
    await assertFails(setDoc(doc(db('carol'), 'households/SK-CAROL5'), {
      name: 'Carols', members: ['carol'], admin: 'carol', mealPlanStartWeekday: 8,
    }));
  });

  test('medlemmer opretter genkøbs-varer; eve kan hverken læse eller oprette', async () => {
    await assertSucceeds(setDoc(doc(db('bob'), 'households/HH_A/recurring_items/r2'), item('bob')));
    await assertFails(getDocs(collection(db('eve'), 'households/HH_A/recurring_items')));
    await assertFails(setDoc(doc(db('eve'), 'households/HH_A/recurring_items/r3'), item('eve')));
  });

  // Spejler RecurringItemsRepository.createAndAddNow (#34).
  const addNow = (uid, createdBy = uid) => {
    const s = db(uid);
    const batch = writeBatch(s);
    const id = 'rec_r5_2026-10-05';
    batch.set(doc(s, 'households/HH_A/recurring_items/r5'),
      { ...item(createdBy), nextDate: '2026-10-12', lastGroceryItemId: id });
    batch.set(doc(s, `households/HH_A/grocery_list/${id}`), {
      name: 'Mælk', quantity: '2', unit: 'l', category: 'Mejeri',
      source: 'recurring', recurringId: 'r5', isChecked: false,
    });
    batch.set(doc(s, 'households/HH_A/item_history/mælk'), {
      name: 'Mælk', category: 'Mejeri', unit: 'l', quantity: '2',
      useCount: increment(1), lastUsed: serverTimestamp(),
    }, { merge: true });
    return batch.commit();
  };

  const nothingWritten = () => env.withSecurityRulesDisabled(async (ctx) => {
    const s = ctx.firestore();
    for (const p of ['recurring_items/r5', 'grocery_list/rec_r5_2026-10-05', 'item_history/mælk']) {
      if ((await getDoc(doc(s, `households/HH_A/${p}`))).exists()) throw new Error(`${p} blev skrevet`);
    }
  });

  test('på listen nu: et medlem skriver vare, genkøb og historik i ét batch', async () => {
    await assertSucceeds(addNow('bob'));
  });

  test('på listen nu: eve og en forfalsket createdBy afvises, og intet skrives', async () => {
    await assertFails(addNow('eve'));
    await assertFails(addNow('bob', 'alice'));
    await nothingWritten();
  });

  test('en ny husstand må oprettes med en indkøbsdag', async () => {
    await assertSucceeds(setDoc(doc(db('carol'), 'households/SK-CAROL'), {
      name: 'Carols', members: ['carol'], admin: 'carol', shoppingWeekday: 5,
    }));
  });
});

// ── Varehistorik (#28) ────────────────────────────────────────────────────────
// Spejler ItemHistoryWriter (set + merge + increment i samme batch som varen),
// ItemHistoryRepository.fetch/remove og kontosletningen.

describe('varehistorik', () => {
  const entry = (over = {}) => ({
    name: 'Hakket oksekød', category: 'Kød', unit: 'g', quantity: '500',
    useCount: 1, lastUsed: serverTimestamp(), ...over,
  });
  const hist = (uid, key = 'hakket oksekød') => doc(db(uid), `households/HH_A/item_history/${key}`);

  test('medlemmer kan oprette, læse og slette historikposter', async () => {
    await assertSucceeds(setDoc(hist('bob'), entry()));
    await assertSucceeds(getDoc(hist('alice')));
    await assertSucceeds(getDocs(query(collection(db('alice'), 'households/HH_A/item_history'),
      orderBy('lastUsed', 'desc'), limit(500))));
    await assertSucceeds(deleteDoc(hist('alice')));
  });

  test('en vare med og uden enhed og mængde (null) accepteres', async () => {
    await assertSucceeds(setDoc(hist('bob', 'salt'), entry({ name: 'Salt', unit: null, quantity: null })));
    await assertSucceeds(setDoc(hist('bob', 'peber'), (({ unit, quantity, ...r }) => r)(entry({ name: 'Peber' }))));
  });

  test('set med merge og increment tæller op, også i et batch med varen', async () => {
    const s = db('bob');
    for (let i = 0; i < 2; i++) {
      const batch = writeBatch(s);
      batch.set(doc(s, `households/HH_A/grocery_list/n${i}`), { name: 'Hakket oksekød' });
      batch.set(doc(s, 'households/HH_A/item_history/hakket oksekød'),
        { ...entry(), useCount: increment(1) }, { merge: true });
      await assertSucceeds(batch.commit());
    }
    await env.withSecurityRulesDisabled(async (ctx) => {
      const d = await getDoc(doc(ctx.firestore(), 'households/HH_A/item_history/hakket oksekød'));
      if (d.data().useCount !== 2) throw new Error(`useCount ${d.data().useCount}`);
    });
  });

  test('en post med seneste stavemåde kan overskrives af et medlem', async () => {
    await assertSucceeds(setDoc(hist('bob'), entry()));
    await assertSucceeds(setDoc(hist('alice'), entry({ name: 'Hakket Oksekød', useCount: increment(1) }), { merge: true }));
  });

  test('eve kan hverken læse, skrive eller slette Familien A\'s historik', async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await setDoc(doc(ctx.firestore(), 'households/HH_A/item_history/smør'), { name: 'Smør', category: 'Mejeri', useCount: 1 });
    });
    await assertFails(getDoc(hist('eve', 'smør')));
    await assertFails(getDocs(collection(db('eve'), 'households/HH_A/item_history')));
    await assertFails(setDoc(hist('eve', 'x'), entry()));
    await assertFails(deleteDoc(hist('eve', 'smør')));
  });

  test('ugyldige felter afvises', async () => {
    const bad = [
      entry({ name: '' }),
      entry({ name: 'x'.repeat(81) }),
      entry({ name: 5 }),
      entry({ category: '' }),
      entry({ category: 'x'.repeat(41) }),
      entry({ unit: 'x'.repeat(21) }),
      entry({ unit: 3 }),
      entry({ quantity: '12345678901' }),
      entry({ quantity: 5 }),
      entry({ useCount: -1 }),
      entry({ useCount: '1' }),
      entry({ useCount: 1.5 }),
      entry({ lastUsed: Date.now() }),
      entry({ lastUsed: '2026-10-12' }),
      entry({ extra: 'felt' }),
      (({ lastUsed, ...r }) => r)(entry()),
      (({ name, ...r }) => r)(entry()),
    ];
    for (const [i, data] of bad.entries()) {
      await assertFails(setDoc(hist('bob', `bad${i}`), data));
    }
  });

  test('grænseværdier accepteres', async () => {
    await assertSucceeds(setDoc(hist('bob', 'max'), entry({
      name: 'x'.repeat(80), category: 'y'.repeat(40), unit: 'u'.repeat(20), quantity: 'q'.repeat(10),
    })));
  });

  test('et medlem der er fjernet fra husstanden mister adgangen', async () => {
    await assertSucceeds(setDoc(hist('bob'), entry()));
    await env.withSecurityRulesDisabled(async (ctx) => {
      await updateDoc(doc(ctx.firestore(), 'households/HH_A'), { members: ['alice'] });
    });
    await assertFails(getDoc(hist('bob')));
    await assertFails(setDoc(hist('bob'), entry()));
  });
});

// ── Måltider i madplanen ──────────────────────────────────────────────────────
// Spejler HouseholdNotifier.setMealTypes: et personligt valg på profilen.

describe('måltider i madplanen', () => {
  test('ejeren vælger sine måltider', async () => {
    await assertSucceeds(setDoc(doc(db('bob'), 'users/bob'),
      { mealTypes: ['breakfast', 'dinner'] }, { merge: true }));
    await assertSucceeds(updateDoc(doc(db('bob'), 'users/bob'), { mealTypes: ['dinner'] }));
  });

  test('ugyldige valg afvises', async () => {
    const bob = doc(db('bob'), 'users/bob');
    await assertFails(updateDoc(bob, { mealTypes: [] }));
    await assertFails(updateDoc(bob, { mealTypes: ['dinner', 'brunch'] }));
    await assertFails(updateDoc(bob, { mealTypes: 'dinner' }));
    await assertFails(updateDoc(bob, {
      mealTypes: ['breakfast', 'lunch', 'dinner', 'snack', 'dinner'],
    }));
  });

  test('en ny profil må oprettes med måltider', async () => {
    await assertSucceeds(setDoc(doc(db('carol'), 'users/carol'),
      { displayName: 'Carol', mealTypes: ['lunch'] }));
  });

  test('alice kan ikke ændre bobs måltider', async () => {
    await assertFails(updateDoc(doc(db('alice'), 'users/bob'), { mealTypes: ['snack'] }));
  });
});

describe('opslagstavle', () => {
  // alice er admin i Familien A, bob er medlem, eve er udefra.
  const IMG = 'https://firebasestorage.googleapis.com/v0/b/siet-8630a.appspot.com/o/' +
    'households%2FHH_A%2Fboard%2Fabc.jpg?alt=media&token=t';
  const base = (uid) => ({ authorId: uid, createdAt: 1759320000000, isPinned: false });
  const note = (uid, id) => doc(db(uid), `households/HH_A/board_notes/${id}`);

  beforeEach(async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      const s = ctx.firestore();
      await setDoc(doc(s, 'households/HH_A/board_notes/bobs'), { type: 'text', text: 'hej', ...base('bob') });
      await setDoc(doc(s, 'households/HH_A/board_notes/alices'), { type: 'text', text: 'hej', ...base('alice') });
      await setDoc(doc(s, 'households/HH_A/board_notes/list'), {
        type: 'checklist', title: 'L', items: ['a', 'b'], done: [], ...base('alice'),
      });
    });
  });

  test('medlemmer kan hente tavlen; eve og ikke-loggede ind kan ikke', async () => {
    const q = (s) => query(collection(s, 'households/HH_A/board_notes'), orderBy('createdAt', 'desc'), limit(100));
    await assertSucceeds(getDocs(q(db('bob'))));
    await assertFails(getDocs(q(db('eve'))));
    await assertFails(getDoc(doc(env.unauthenticatedContext().firestore(), 'households/HH_A/board_notes/bobs')));
  });

  test('gyldige sedler af alle tre typer kan oprettes', async () => {
    await assertSucceeds(setDoc(note('bob', 'n1'), { type: 'text', text: 'a'.repeat(500), ...base('bob') }));
    await assertSucceeds(setDoc(note('bob', 'n2'), { type: 'checklist', title: 'W', items: ['x'], done: [], ...base('bob') }));
    await assertSucceeds(setDoc(note('bob', 'n3'), { type: 'photo', imageUrl: IMG, caption: '', ...base('bob') }));
  });

  test('man kan ikke skrive i en andens navn, og eve kan ikke oprette', async () => {
    await assertFails(setDoc(note('bob', 'x1'), { type: 'text', text: 'x', ...base('alice') }));
    await assertFails(setDoc(note('eve', 'x2'), { type: 'text', text: 'x', ...base('eve') }));
  });

  test('ugyldigt indhold afvises', async () => {
    const bad = [
      { type: 'text', text: '', ...base('bob') },
      { type: 'text', text: 'a'.repeat(501), ...base('bob') },
      { type: 'poll', text: 'x', ...base('bob') },
      { type: 'text', text: 'x', admin: true, ...base('bob') },
      { type: 'text', text: 'x', authorId: 'bob', createdAt: 'nu', isPinned: false },
      { type: 'checklist', title: 'W', items: [], done: [], ...base('bob') },
      { type: 'checklist', title: 'W', items: Array(21).fill('x'), done: [], ...base('bob') },
    ];
    for (const [i, d] of bad.entries()) await assertFails(setDoc(note('bob', `bad${i}`), d));
  });

  test('billeder skal ligge i husstandens egen tavle-mappe', async () => {
    for (const url of ['https://evil.com/p.gif', IMG.replace('HH_A', 'HH_E'), IMG.replace('board', 'grocery')]) {
      await assertFails(setDoc(note('bob', 'p'), { type: 'photo', imageUrl: url, caption: '', ...base('bob') }));
    }
  });

  test('alle kan fastgøre og krydse af, men ikke ændre indholdet', async () => {
    await assertSucceeds(updateDoc(note('bob', 'alices'), { isPinned: true }));
    await assertSucceeds(updateDoc(note('bob', 'list'), { done: [1] }));
    await assertFails(updateDoc(note('bob', 'alices'), { text: 'hacket' }));
    await assertFails(updateDoc(note('bob', 'alices'), { authorId: 'bob' }));
    await assertFails(updateDoc(note('bob', 'list'), { items: ['z', 'z'] }));
    await assertFails(updateDoc(note('bob', 'bobs'), { done: [0] }));
    await assertFails(updateDoc(note('bob', 'bobs'), { isPinned: 'ja' }));
    await assertFails(updateDoc(note('eve', 'bobs'), { isPinned: true }));
  });

  test('kun forfatteren eller admin kan slette', async () => {
    await assertFails(deleteDoc(note('bob', 'alices')));
    await assertFails(deleteDoc(note('eve', 'bobs')));
    await assertSucceeds(deleteDoc(note('bob', 'bobs')));
    // alice er admin og må slette bobs seddel.
    await setDoc(note('bob', 'bobs2'), { type: 'text', text: 'x', ...base('bob') });
    await assertSucceeds(deleteDoc(note('alice', 'bobs2')));
  });

  test('en admin fra en anden husstand kan ikke slette', async () => {
    await assertFails(deleteDoc(note('eve', 'alices')));
  });
});
