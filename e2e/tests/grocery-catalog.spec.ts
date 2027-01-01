import { test, expect, flt } from '../helpers/fixtures';
import { readCollection, seedHousehold, setDoc } from '../helpers/emulator';
import { login, openTab, typeInto } from '../helpers/app';
import type { Page } from '@playwright/test';

/**
 * Standardvarer (#74) gennem de rigtige firestore.rules: en ny husstand uden
 * historik får forslag, og intet skrives, før en vare faktisk bruges.
 */
const NAME_FIELD = 'Hvad skal du bruge? (f.eks. Mælk)';
const MILK = /Brug vare: Mælk, Mejeri · 1 l/;

const history = (householdId: string) => readCollection(`households/${householdId}/item_history`);

/** Skriver "mæ" i hurtig-tilføj og venter på [suggestion] (historikken hentes asynkront). */
async function typeUntilSuggested(page: Page, suggestion: RegExp): Promise<void> {
  await expect(async () => {
    await page.getByRole('textbox', { name: /Søg eller tilføj vare/ }).click();
    await page.waitForFunction(() => {
      const a = document.activeElement;
      return !!a && (a.tagName === 'INPUT' || a.tagName === 'TEXTAREA');
    });
    await page.keyboard.press('Control+A');
    await page.keyboard.type('mæ', { delay: 20 });
    await expect(page.getByRole('button', { name: suggestion })).toBeVisible({ timeout: 4_000 });
  }).toPass({ timeout: 30_000 });
}

test.describe('standardvarer for en ny husstand (#74)', () => {
  test('hurtig-tilføj foreslår Mælk uden "Fjern forslag", og et tryk gemmer den', async ({ page }) => {
    const user = await seedHousehold();
    await login(page, user);
    await openTab(page, 'Indkøb');
    await expect(flt(page, 'Indkøbslisten er tom')).toBeVisible();

    await typeUntilSuggested(page, MILK);
    await expect(page.getByRole('button', { name: 'Fjern forslag' })).toHaveCount(0);
    expect(await history(user.householdId)).toHaveLength(0);

    await page.getByRole('button', { name: MILK }).click();
    await expect
      .poll(async () =>
        (await readCollection(`households/${user.householdId}/grocery_list`)).map((g) => [
          g.name,
          g.category,
          g.quantity,
          g.unit,
        ]),
      )
      .toEqual([['Mælk', 'Mejeri', '1', 'l']]);
    await expect.poll(async () => (await history(user.householdId)).length).toBe(1);
    expect((await history(user.householdId))[0]).toMatchObject({
      id: 'mælk',
      name: 'Mælk',
      category: 'Mejeri',
      unit: 'l',
      quantity: '1',
      useCount: 1,
    });
  });

  test('"Tilføj vare" foreslår det samme og udfylder felterne', async ({ page }) => {
    const user = await seedHousehold();
    await login(page, user);
    await openTab(page, 'Indkøb');
    await expect(flt(page, 'Indkøbslisten er tom')).toBeVisible();

    await page.getByRole('button', { name: 'Tilføj vare', exact: true }).click();
    await typeInto(page, NAME_FIELD, 'mæ');
    const milk = page.getByRole('button', { name: MILK });
    await expect(milk).toBeVisible();
    await expect(page.getByRole('button', { name: 'Fjern forslag' })).toHaveCount(0);
    expect(await history(user.householdId)).toHaveLength(0);

    await milk.click();
    await page.getByRole('button', { name: 'Tilføj til liste', exact: true }).click();
    await expect
      .poll(async () =>
        (await readCollection(`households/${user.householdId}/grocery_list`)).map((g) => [
          g.name,
          g.category,
          g.quantity,
          g.unit,
        ]),
      )
      .toEqual([['Mælk', 'Mejeri', '1', 'l']]);
    await expect.poll(async () => (await history(user.householdId)).map((h) => h.category)).toEqual(['Mejeri']);
  });

  test('husstandens egen Mælk vinder over standardvaren', async ({ page }) => {
    const user = await seedHousehold();
    await setDoc(`households/${user.householdId}/item_history/mælk`, {
      name: 'Mælk',
      category: 'Drikkevarer',
      unit: 'pk',
      quantity: '2',
      useCount: 1,
      lastUsed: new Date(),
    });
    await login(page, user);
    await openTab(page, 'Indkøb');

    await typeUntilSuggested(page, /Brug tidligere vare: Mælk, Drikkevarer · 2 pk/);
    await expect(page.getByRole('button', { name: MILK })).toHaveCount(0);
  });
});
