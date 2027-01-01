import { test, expect, flt } from '../helpers/fixtures';
import { readCollection, seedHousehold, seedRecipe, setDoc } from '../helpers/emulator';
import { login, openTab } from '../helpers/app';

/**
 * #32: Bo giver, ændrer og fjerner en bedømmelse på en af Annas delte
 * opskrifter gennem de rigtige regler. Opskriften har to bedømmelser i
 * forvejen, så gennemsnittet dukker op med Bos (3) og forsvinder igen.
 * Reglerne testes i rules_test/recipe_rating.test.js.
 */
test('giv, ændr og fjern en bedømmelse på en delt opskrift', async ({ page }) => {
  const anna = await seedHousehold({ name: 'Anna Hansen', householdName: 'Annas Skafferi' });
  const bo = await seedHousehold({ name: 'Bo Jensen', householdName: 'Bos Skafferi' });
  const shared = (id: string, title: string) =>
    seedRecipe({
      id,
      title,
      householdId: anna.householdId,
      createdBy: anna.uid,
      visibility: 'public',
      authorName: 'Anna',
    });
  const seedRating = (recipeId: string, uid: string, stars: number) =>
    setDoc(`recipes/${recipeId}/ratings/${uid}`, {
      uid,
      stars,
      createdAt: new Date('2026-03-01T10:00:00Z'),
      updatedAt: new Date('2026-03-01T10:00:00Z'),
    });
  await shared('r-lasagne', 'Annas lasagne');
  await shared('r-suppe', 'Annas suppe');
  await seedRating('r-lasagne', 'u1', 5);
  await seedRating('r-lasagne', 'u2', 3);
  for (const uid of ['u1', 'u2', 'u3']) await seedRating('r-suppe', uid, 5);

  const mine = async () =>
    (await readCollection('recipes/r-lasagne/ratings')).find((r) => r.id === bo.uid) ?? null;
  const star = (n: number) => page.getByRole('button', { name: `Bedøm ${n} ud af 5 stjerner` });

  await login(page, bo);
  await openTab(page, 'Opskrifter');
  await page.getByRole('radio', { name: 'Fællesskab' }).click();

  // Kortene: gennemsnit ved 3 bedømmelser, "Ny" ved færre.
  await expect(flt(page, /Gennemsnit 5,0 af 5, 3 bedømmelser/)).toBeVisible();
  await expect(page.getByRole('button', { name: /Ny[\s\S]*Annas lasagne/ }).first()).toBeVisible();

  await page.getByRole('button', { name: /Annas lasagne/ }).first().click();
  await expect(flt(page, 'Din bedømmelse')).toBeVisible();
  await expect(flt(page, /mindst 3 bedømmelser/)).toBeVisible();

  // ── Giv 4 stjerner ────────────────────────────────────────────────────────
  await star(4).click();
  await expect.poll(async () => (await mine())?.stars).toBe(4);
  const first = (await mine())!;
  expect(first.uid).toBe(bo.uid);
  await expect(flt(page, 'Gennemsnit 4,0 af 5, 3 bedømmelser')).toBeVisible();

  // ── Ændr til 1 (createdAt bevares) ────────────────────────────────────────
  await star(1).click();
  await expect.poll(async () => (await mine())?.stars).toBe(1);
  expect((await mine())!.createdAt).toBe(first.createdAt);
  await expect(flt(page, 'Gennemsnit 3,0 af 5, 3 bedømmelser')).toBeVisible();

  // ── Tryk på den valgte igen: fjernet ──────────────────────────────────────
  await star(1).click();
  await expect.poll(mine).toBeNull();
  await expect(flt(page, /mindst 3 bedømmelser/)).toBeVisible();
  expect((await readCollection('recipes/r-lasagne/ratings')).length).toBe(2);
  await expect(flt(page, /Kunne ikke gemme/)).toHaveCount(0);
});
