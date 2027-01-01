import type { Page } from '@playwright/test';
import { test, expect, flt } from '../helpers/fixtures';
import {
  readMealSlot,
  seedHousehold,
  seedMealPlan,
  seedRecipe,
  updateMealSlot,
} from '../helpers/emulator';
import { login, mealCard, openTab, pinClock, SATURDAY, selectPlanDay, SUNDAY } from '../helpers/app';

test.describe('madplan', () => {
  // Regressionstests for #24 (rettet i PR #38).
  test('opskrift i madplanen overlever genindlæsning (#24)', async ({ page }) => {
    const { now, weekday } = await pinClock(page);
    const user = await seedHousehold();
    await seedRecipe({
      id: 'r-lasagne',
      title: 'Lasagne e2e',
      householdId: user.householdId,
      createdBy: user.uid,
    });
    await seedMealPlan(user.householdId, { [weekday]: { dinner: { recipeId: 'r-lasagne' } } }, now);

    await login(page, user);
    await openTab(page, 'Madplan');
    await selectPlanDay(page, weekday, now);

    await expect(mealCard(page, 'Aftensmad', 'Lasagne e2e')).toBeVisible();

    // Genindlæsning svarer til at lukke og åbne appen igen (login ligger i IndexedDB).
    await page.reload();
    await expect(flt(page, 'Overfør til indkøb')).toBeVisible({ timeout: 45_000 });
    // Valgt dag er i dag efter opstart; vi vælger den alligevel udtrykkeligt.
    await selectPlanDay(page, weekday, now);
    await expect(mealCard(page, 'Aftensmad', 'Lasagne e2e')).toBeVisible();
  });

  test('madplanen opdateres live uden genindlæsning (#24)', async ({ page }) => {
    const { now, weekday } = await pinClock(page);
    const user = await seedHousehold();
    await seedMealPlan(user.householdId, { [weekday]: { dinner: { directEntry: 'Aftensmad fra start' } } }, now);

    await login(page, user);
    await openTab(page, 'Madplan');
    await selectPlanDay(page, weekday, now);
    await expect(mealCard(page, 'Aftensmad', 'Aftensmad fra start')).toBeVisible();

    // En anden enhed ændrer frokosten, mens siden er åben.
    await updateMealSlot(user.householdId, weekday, 'lunch', { directEntry: 'Frokost fra anden enhed' }, now);
    await expect(mealCard(page, 'Frokost', 'Frokost fra anden enhed')).toBeVisible({ timeout: 10_000 });
  });

  // #63: alle 7 dage skal kunne ses uden at scrolle sidelæns.
  test('alle ugens dage er synlige uden at scrolle, og søndag kan vælges (#63)', async ({ page }) => {
    const { now } = await pinClock(page);
    const user = await seedHousehold();
    await seedMealPlan(user.householdId, { Søndag: { dinner: { directEntry: 'Søndagssteg' } } }, now);

    await page.setViewportSize({ width: 390, height: 844 });
    await login(page, user);
    await openTab(page, 'Madplan');

    for (const day of ['Mandag', 'Tirsdag', 'Onsdag', 'Torsdag', 'Fredag', 'Lørdag', 'Søndag']) {
      await expect(page.getByRole('button', { name: new RegExp(`^${day} \\d+\\. `) }).first()).toBeInViewport();
    }

    const sunday = new Date(now.getFullYear(), now.getMonth(), now.getDate() - ((now.getDay() + 6) % 7) + 6);
    await selectPlanDay(page, 'Søndag', sunday);
    await expect(mealCard(page, 'Aftensmad', 'Søndagssteg')).toBeVisible();
  });

  // #27: ugens aftensmad skal kunne ses uden at trykke på hver dag.
  test('ugens aftensmad vises i oversigten uden at vælge dagen (#27)', async ({ page }) => {
    const { now } = await pinClock(page);
    await expectDinnerOverview(page, now, { weekendCard: false });
  });
});

/**
 * Lægger søndagens aftensmad og finder den i "Ugens aftensmad" under dagens
 * måltider. Striben og oversigtens række har samme label
 * ("Søndag 18. oktober, aftensmad: ..."), så rækken kendes på at stå under
 * overskriften. Flutter udelader det, der er uden for skærmen, fra
 * tilgængelighedstræet, så der scrolles med musehjulet, til rækken findes.
 */
async function expectDinnerOverview(page: Page, now: Date, { weekendCard }: { weekendCard: boolean }): Promise<void> {
  const user = await seedHousehold();
  await seedMealPlan(user.householdId, { Søndag: { dinner: { directEntry: 'Søndagssteg oversigt' } } }, now);

  await login(page, user);
  await openTab(page, 'Madplan');

  // Ingen selectPlanDay: først stribens felt.
  const label = /^Søndag \d+\. \p{L}+, aftensmad: Søndagssteg oversigt$/u;
  const buttons = page.getByRole('button', { name: label });
  await expect(buttons.first()).toBeInViewport();
  // Før der scrolles, for kortet står øverst og ville ellers være ude af træet.
  await expect(flt(page, 'Planlægger du næste uge?')).toHaveCount(weekendCard ? 1 : 0);

  const heading = flt(page, 'Ugens aftensmad');
  const row = buttons.last(); // oversigtens række, når den er i træet
  const size = page.viewportSize()!;
  await page.mouse.move(size.width / 2, size.height / 2);
  await expect(async () => {
    await page.mouse.wheel(0, 300);
    await expect(heading).toBeInViewport({ timeout: 500 });
    await expect(row).toBeInViewport({ timeout: 500 });
    const headingBox = await heading.boundingBox();
    const rowBox = await row.boundingBox();
    expect(rowBox!.y).toBeGreaterThan(headingBox!.y);
  }).toPass({ timeout: 15_000 });
  await expect(heading).toBeVisible();
  await expect(row).toBeVisible();
  // Dage uden aftensmad er markeret. Rækkens synlige "Ikke planlagt" er ikke i
  // tilgængelighedstræet; dér hedder den "..., ingen aftensmad planlagt".
  const empty = page.getByRole('button', { name: /^Lørdag \d+\. \p{L}+, ingen aftensmad planlagt$/u }).last();
  await expect(empty).toBeVisible();
  expect((await empty.boundingBox())!.y).toBeGreaterThan((await heading.boundingBox())!.y);
}

// Weekenden har et ekstra kort øverst, der skubber indholdet ned.
for (const [dayName, date] of [
  ['lørdag', SATURDAY],
  ['søndag', SUNDAY],
] as const) {
  test.describe(`madplan i weekenden (${dayName})`, () => {
    test(`${dayName}: weekendkortet vises, og fjern + Fortryd virker`, async ({ page }) => {
      const { now, weekday } = await pinClock(page, date);
      const user = await seedHousehold();
      await seedRecipe({ id: 'r-lasagne', title: 'Lasagne e2e', householdId: user.householdId, createdBy: user.uid });
      await seedMealPlan(user.householdId, { [weekday]: { dinner: { recipeId: 'r-lasagne' } } }, now);

      await login(page, user);
      await openTab(page, 'Madplan');
      await expect(flt(page, 'Planlægger du næste uge?')).toBeVisible();
      await selectPlanDay(page, weekday, now);

      await mealCard(page, 'Aftensmad', 'Lasagne e2e').click();
      await page.getByRole('button', { name: 'Fjern fra madplanen' }).click();
      await expect(mealCard(page, 'Aftensmad', 'Tilføj aftensmad')).toBeVisible();
      await expect
        .poll(() => readMealSlot(user.householdId, weekday, 'dinner', now))
        .toEqual({ recipeId: null, directEntry: null });

      await page.getByRole('button', { name: 'Fortryd' }).click();
      await expect(mealCard(page, 'Aftensmad', 'Lasagne e2e')).toBeVisible();
      await expect
        .poll(() => readMealSlot(user.householdId, weekday, 'dinner', now))
        .toEqual({ recipeId: 'r-lasagne', directEntry: null });
    });

    test(`${dayName}: ugens aftensmad vises i oversigten (#27)`, async ({ page }) => {
      const { now } = await pinClock(page, date);
      await expectDinnerOverview(page, now, { weekendCard: true });
    });
  });
}
