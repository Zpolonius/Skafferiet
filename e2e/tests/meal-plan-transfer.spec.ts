import { test, expect, flt } from '../helpers/fixtures';
import { readCollection, seedHousehold, seedMealPlan, seedRecipe, setDoc } from '../helpers/emulator';
import { login, mealCard, openTab, pinClock, selectPlanDay } from '../helpers/app';

/**
 * #76, gennem de rigtige firestore.rules: "Overfør til indkøb" lægger ens varer
 * sammen, både ugens retter og en ukrydset linje på listen.
 */
test.describe('overfør madplanen til indkøb (#76)', () => {
  test('to retter og en linje på listen bliver til én linje', async ({ page }) => {
    const { now } = await pinClock(page);
    const user = await seedHousehold();
    const beef = { name: 'Hakket oksekød', quantity: 200, unit: 'g', category: 'Kød' };
    for (const [id, title] of [['r-bolognese', 'Bolognese e2e'], ['r-chili', 'Chili e2e']]) {
      await seedRecipe({
        id,
        title,
        householdId: user.householdId,
        createdBy: user.uid,
        ingredients: [beef],
      });
    }
    await seedMealPlan(
      user.householdId,
      { Mandag: { dinner: { recipeId: 'r-bolognese' } }, Tirsdag: { lunch: { recipeId: 'r-chili' } } },
      now,
    );
    await setDoc(`households/${user.householdId}/grocery_list/seeded`, {
      name: beef.name,
      category: beef.category,
      quantity: '100',
      unit: beef.unit,
      isChecked: false,
      source: 'manual',
      createdAt: now.getTime(),
      sortOrder: now.getTime(),
    });

    await login(page, user);
    await openTab(page, 'Madplan');
    // Retterne skal være hentet, før der overføres.
    await selectPlanDay(page, 'Mandag', new Date(2026, 9, 12));
    await expect(mealCard(page, 'Aftensmad', 'Bolognese e2e')).toBeVisible();
    await page.getByRole('button', { name: 'Overfør til indkøb' }).click();

    await expect(flt(page, '1 vare opdateret på indkøbslisten')).toBeVisible();
    await expect
      .poll(async () =>
        (await readCollection(`households/${user.householdId}/grocery_list`)).map((i) => [
          i.name,
          i.quantity,
          i.unit,
          i.source,
        ]),
      )
      .toEqual([['Hakket oksekød', '500', 'g', 'manual']]);
    await expect
      .poll(async () =>
        (await readCollection(`households/${user.householdId}/item_history`)).map((h) => h.useCount),
      )
      .toEqual([2]);
  });
});
