import { test, expect, flt } from '../helpers/fixtures';
import { readCollection, seedHousehold, seedRecipe } from '../helpers/emulator';
import { login, openTab, typeInto } from '../helpers/app';

/**
 * #75, gennem de rigtige firestore.rules: en vare der allerede står ukrydset
 * på indkøbslisten lægges oveni linjen. Det gælder både arket "Tilføj vare" og
 * "Tilføj til indkøb" fra en opskrift (ét batch, hvor to ens ingredienser
 * også skriver det samme historikdokument to gange).
 */

/** Linjerne på listen som [navn, mængde, enhed], sorteret efter navn. */
async function lines(householdId: string) {
  return (await readCollection(`households/${householdId}/grocery_list`))
    .map((i) => [i.name, i.quantity, i.unit])
    .sort((a, b) => String(a[0]).localeCompare(String(b[0]), 'da'));
}

async function useCounts(householdId: string) {
  return Object.fromEntries(
    (await readCollection(`households/${householdId}/item_history`)).map((h) => [h.name, h.useCount]),
  );
}

test.describe('sammenlægning på indkøbslisten (#75)', () => {
  test('samme vare to gange fra "Tilføj vare" giver én linje', async ({ page }) => {
    const user = await seedHousehold();
    await login(page, user);
    await openTab(page, 'Indkøb');
    await expect(flt(page, 'Indkøbslisten er tom')).toBeVisible();

    // "Mælk" er en standardvare, så arket udfylder 1 l.
    const addMilk = async () => {
      await page.getByRole('button', { name: 'Tilføj vare', exact: true }).click();
      await typeInto(page, 'Hvad skal du bruge? (f.eks. Mælk)', 'Mælk');
      await page.getByRole('button', { name: 'Tilføj til liste', exact: true }).click();
    };
    await addMilk();
    await expect.poll(() => lines(user.householdId)).toEqual([['Mælk', '1', 'l']]);
    await addMilk();

    await expect.poll(() => lines(user.householdId)).toEqual([['Mælk', '2', 'l']]);
    await expect.poll(() => useCounts(user.householdId)).toEqual({ Mælk: 2 });
  });

  test('en opskrift tilføjet to gange fordobler ikke linjerne', async ({ page }) => {
    const user = await seedHousehold();
    await seedRecipe({
      id: 'r1',
      title: 'Pandekager',
      householdId: user.householdId,
      createdBy: user.uid,
      ingredients: ['Æg', 'Mel', 'Æg'],
    });
    await login(page, user);
    await openTab(page, 'Opskrifter');
    await page.getByRole('button', { name: /Pandekager/ }).first().click();
    const add = page.getByRole('button', { name: 'Tilføj til indkøb', exact: true });

    await add.click();
    await expect.poll(() => lines(user.householdId)).toEqual([
      ['Æg', '2', 'stk'],
      ['Mel', '1', 'stk'],
    ].sort((a, b) => a[0].localeCompare(b[0], 'da')));

    await add.click();
    await expect.poll(() => lines(user.householdId)).toEqual([
      ['Æg', '4', 'stk'],
      ['Mel', '2', 'stk'],
    ].sort((a, b) => a[0].localeCompare(b[0], 'da')));
    await expect.poll(() => useCounts(user.householdId)).toEqual({ Æg: 4, Mel: 2 });
  });
});
