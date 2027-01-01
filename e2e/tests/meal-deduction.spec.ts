import { test, expect, flt } from '../helpers/fixtures';
import { danishWeekday, readCollection, seedHousehold, setDoc, updateMealSlot } from '../helpers/emulator';
import { login } from '../helpers/app';

/** Madplanen trækkes fra Køleskabet dagen efter (#83), gennem de rigtige firestore.rules. */
test.describe('Madplanen trækkes fra Køleskabet (#83)', () => {
  const daysAgo = (n: number) => {
    const d = new Date();
    return new Date(d.getFullYear(), d.getMonth(), d.getDate() - n);
  };
  const key = (d: Date) =>
    `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;

  async function seed(through: Date | null) {
    const user = await seedHousehold();
    const home = `households/${user.householdId}`;
    await setDoc('recipes/r1', {
      title: 'Lasagne', titleLower: 'lasagne', visibility: 'household', createdAt: new Date(),
      category: 'RecipeCategory.aftensmad', calories: 450, time: '30 min', instructions: ['Lav maden.'],
      ingredients: [{ name: 'Mælk', quantity: 2, unit: 'dl', category: 'Mejeri' }],
      householdId: user.householdId, createdBy: user.uid,
    });
    await setDoc(`${home}/pantry_items/p`, {
      name: 'Mælk', quantity: '1', unit: 'l', category: 'Mejeri', createdAt: 1, updatedAt: 1,
    });
    const yesterday = daysAgo(1);
    await updateMealSlot(user.householdId, danishWeekday(yesterday), 'dinner', { recipeId: 'r1' }, yesterday);
    if (through) await setDoc(`${home}/pantry_state/meals`, { through: key(through), meals: [] });
    const pantry = async () =>
      (await readCollection(`${home}/pantry_items`)).map((i) => `${i.name} ${i.quantity} ${i.unit}`);
    const state = async () => (await readCollection(`${home}/pantry_state`))[0];
    return { user, pantry, state };
  }

  test('gårsdagens ret trækkes fra og kan fortrydes', async ({ page }) => {
    const { user, pantry } = await seed(daysAgo(2));
    await login(page, user);
    await expect(flt(page, 'Lasagne · i går')).toBeVisible();
    expect(await pantry()).toEqual(['Mælk 8 dl']);
    await page.getByRole('button', { name: 'Fortryd Lasagne' }).click();
    await expect.poll(pantry).toEqual(['Mælk 1 l']);
    await page.reload();
    await expect(flt(page, 'Dagens Plan')).toBeVisible({ timeout: 45_000 });
    await page.waitForTimeout(2000);
    expect(await pantry()).toEqual(['Mælk 1 l']);
  });

  test('en eksisterende husstand får ikke gamle dage trukket fra', async ({ page }) => {
    const { user, pantry, state } = await seed(null);
    await login(page, user);
    await expect.poll(async () => (await state())?.through).toBe(key(daysAgo(1)));
    expect(await pantry()).toEqual(['Mælk 1 l']);
  });

  test('to telefoner samtidig trækker kun fra én gang', async ({ page, context }) => {
    const { user, pantry, state } = await seed(daysAgo(1));
    await login(page, user);
    const other = await context.newPage();
    await other.goto('/');
    await expect(flt(other, 'Dagens Plan')).toBeVisible({ timeout: 45_000 });
    // Begge apps får på samme tid at vide, at gårsdagen mangler.
    await setDoc(`households/${user.householdId}/pantry_state/meals`, { through: key(daysAgo(2)), meals: [] });
    await expect.poll(async () => (await state()).through).toBe(key(daysAgo(1)));
    await page.waitForTimeout(3000);
    expect(await pantry()).toEqual(['Mælk 8 dl']);
    expect((await state()).meals).toHaveLength(1);
  });
});
