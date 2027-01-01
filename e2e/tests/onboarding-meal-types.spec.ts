import type { Page } from '@playwright/test';
import { test, expect, flt } from '../helpers/fixtures';
import { createAuthUser, danishWeekday, readCollection, readMealSlot, type TestUser } from '../helpers/emulator';
import { openTab, selectPlanDay, typeInto, waitForApp } from '../helpers/app';

/**
 * Ny bruger uden users-dokument (#41). login() i helpers venter på
 * hjemskærmen, så her logges ind frem til onboardingen.
 */
async function startOnboarding(page: Page): Promise<TestUser> {
  const user = await createAuthUser('ny@example.com', 'test1234', 'Ny Bruger');
  await page.goto('/');
  await waitForApp(page);
  await typeInto(page, 'E-mail', user.email);
  await typeInto(page, 'Adgangskode', user.password);
  await page.getByRole('button', { name: 'Log ind', exact: true }).click();
  await expect(flt(page, 'Hvem spiser med?')).toBeVisible({ timeout: 45_000 });
  return user;
}

/** Går til næste trin. Et klik midt i sideskiftet (300 ms) ignoreres, så det afventes. */
async function next(page: Page, heading: string): Promise<void> {
  await page.getByRole('button', { name: 'Næste' }).click();
  await expect(flt(page, heading)).toBeVisible();
  await page.waitForTimeout(500);
}
const finish = (page: Page) => page.getByRole('button', { name: 'Færdiggør og åbn Skafferiet' }).click();

async function userDoc(uid: string): Promise<Record<string, unknown>> {
  const doc = (await readCollection('users')).find((d) => d.id === uid);
  expect(doc).toBeTruthy();
  return doc!;
}

test.describe('onboarding: valg af måltider', () => {
  test('kun frokost: madplanen viser kun Frokost med det første måltid', async ({ page }) => {
    const now = new Date();
    await page.clock.setFixedTime(now);
    const weekday = danishWeekday(now);
    const user = await startOnboarding(page);

    await next(page, 'Hvilke måltider vil du planlægge?');
    await page.getByRole('switch', { name: 'Frokost' }).click();
    await page.getByRole('switch', { name: 'Aftensmad' }).click();
    await next(page, 'Familiens madstil');
    await next(page, 'Frokost i dag');
    await typeInto(page, 'F.eks. Rugbrødsmadder med æg', 'Tunsandwich e2e');
    await finish(page);
    await expect(flt(page, 'Dagens Plan')).toBeVisible({ timeout: 45_000 });

    await openTab(page, 'Madplan');
    await selectPlanDay(page, weekday, now);
    await expect(flt(page, 'Tunsandwich e2e')).toBeVisible();
    await expect(flt(page, 'Frokost')).toBeVisible();
    const host = page.locator('flt-semantics-host');
    for (const hidden of ['Morgenmad', 'Aftensmad', 'Snack']) {
      await expect(host.getByText(hidden).or(host.getByLabel(hidden))).toHaveCount(0);
    }

    const doc = await userDoc(user.uid);
    expect(doc.mealTypes).toEqual(['lunch']);
    expect(doc.hasCompletedOnboarding).toBe(true);
    const householdId = doc.householdId as string;
    expect(await readMealSlot(householdId, weekday, 'lunch', now)).toEqual({
      recipeId: null,
      directEntry: 'Tunsandwich e2e',
    });
    expect(await readMealSlot(householdId, weekday, 'dinner', now)).toBeUndefined();
  });

  // Det store batch (opskrift, madplan, indkøb, historik) mod de rigtige regler.
  test('aftensmad med starter-opskrift gemmes samlet', async ({ page }) => {
    const now = new Date();
    await page.clock.setFixedTime(now);
    const user = await startOnboarding(page);

    await next(page, 'Hvilke måltider vil du planlægge?');
    await next(page, 'Familiens madstil');
    await next(page, 'Hvad skal I have i aften?');
    await finish(page);
    await expect(flt(page, 'Dagens Plan')).toBeVisible({ timeout: 45_000 });

    const doc = await userDoc(user.uid);
    expect(doc.mealTypes).toEqual(['dinner']);
    const householdId = doc.householdId as string;
    const slot = await readMealSlot(householdId, danishWeekday(now), 'dinner', now);
    expect(slot?.recipeId).toBeTruthy();
    expect(await readCollection(`households/${householdId}/grocery_list`)).toHaveLength(6);
  });
});
