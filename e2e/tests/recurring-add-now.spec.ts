import { test, expect, flt } from '../helpers/fixtures';
import { patchDoc, readCollection, seedHousehold } from '../helpers/emulator';
import { login, openTab, pinClock, typeInto } from '../helpers/app';

/**
 * "Gentag automatisk" i "Tilføj vare" (#34), gennem de rigtige
 * firestore.rules: varen skal på listen med det samme, og den automatiske
 * tilføjelse må ikke lægge den på igen i samme periode.
 */
test.describe('fast vare fra "Tilføj vare" (#34)', () => {
  test('står på listen nu og kommer først igen næste periode', async ({ page }) => {
    // Torsdag 15. oktober 2026; husstanden handler om lørdagen.
    await pinClock(page);
    const user = await seedHousehold();
    const household = `households/${user.householdId}`;
    await patchDoc(household, { shoppingWeekday: 6 });
    await login(page, user);
    await openTab(page, 'Indkøb');
    await expect(flt(page, 'Indkøbslisten er tom')).toBeVisible();

    await page.getByRole('button', { name: 'Tilføj vare', exact: true }).click();
    await typeInto(page, 'Hvad skal du bruge? (f.eks. Mælk)', 'Havregryn');
    await page.getByRole('switch', { name: /Gentag automatisk/ }).click();
    await expect(flt(page, /nu og igen fre\. 23\. okt\./)).toBeVisible();
    await page.getByRole('button', { name: 'Gem som fast vare', exact: true }).click();

    await expect(
      flt(page, 'Havregryn er tilføjet og kommer igen hver uge – næste gang fre. 23. okt.'),
    ).toBeVisible();

    const recurring = await readCollection(`${household}/recurring_items`);
    expect(recurring).toHaveLength(1);
    const groceryId = `rec_${recurring[0].id}_2026-10-17`;
    expect(recurring[0]).toMatchObject({ nextDate: '2026-10-24', lastGroceryItemId: groceryId });
    const expected = { id: groceryId, name: 'Havregryn', source: 'recurring', recurringId: recurring[0].id };
    const groceries = await readCollection(`${household}/grocery_list`);
    expect(groceries).toHaveLength(1);
    expect(groceries[0]).toMatchObject(expected);

    // Åbn appen igen samme dag: den automatiske tilføjelse kører, men varen
    // er ikke forfalden, så der er stadig kun den ene.
    await page.reload();
    await openTab(page, 'Indkøb');
    await expect(flt(page, 'Havregryn')).toBeVisible();
    await page.waitForTimeout(2_000);
    expect(await readCollection(`${household}/grocery_list`)).toHaveLength(1);
    expect((await readCollection(`${household}/recurring_items`))[0].nextDate).toBe('2026-10-24');
  });
});
