import { test, expect, flt } from '../helpers/fixtures';
import { readCollection, seedHousehold, setDoc } from '../helpers/emulator';
import { login, openTab } from '../helpers/app';

/** Afkrydsede varer til Køleskabet (#79) gennem de rigtige firestore.rules. */
test.describe('Flyt til Køleskabet (#79)', () => {
  async function seed() {
    const user = await seedHousehold();
    const home = `households/${user.householdId}`;
    const grocery = (id: string, name: string, category: string, isChecked: boolean) =>
      setDoc(`${home}/grocery_list/${id}`, {
        name, quantity: '1', unit: 'l', category, isChecked, source: 'manual', createdAt: 1, sortOrder: 1,
      });
    await grocery('a', 'Mælk', 'Mejeri', true);
    await grocery('b', 'Sæbe', 'Husholdning', true);
    await grocery('c', 'Juice', 'Drikkevarer', false);
    await setDoc(`${home}/pantry_items/p`, {
      name: 'Mælk', quantity: '1', unit: 'l', category: 'Mejeri', createdAt: 1, updatedAt: 1,
    });
    const names = async (c: string) =>
      (await readCollection(`${home}/${c}`)).map((i) => `${i.name} ${i.quantity}`).sort();
    return { user, names };
  }

  test('flyt og fortryd', async ({ page }) => {
    const { user, names } = await seed();
    await login(page, user);
    await openTab(page, 'Indkøb');
    await page.getByRole('button', { name: 'Flyt til Køleskabet' }).click();
    await expect(flt(page, '1 vare flyttet til Køleskabet')).toBeVisible();
    await expect.poll(() => names('pantry_items')).toEqual(['Mælk 2']);
    expect(await names('grocery_list')).toEqual(['Juice 1']);

    await page.getByRole('button', { name: 'Fortryd' }).click();
    await expect.poll(() => names('grocery_list')).toEqual(['Juice 1', 'Mælk 1', 'Sæbe 1']);
    expect(await names('pantry_items')).toEqual(['Mælk 1']);
  });

  test('to telefoner samtidig tæller kun varerne én gang', async ({ page, context }) => {
    const { user, names } = await seed();
    await login(page, user);
    // Samme browserkontekst: den anden fane er allerede logget ind.
    const other = await context.newPage();
    await other.goto('/');
    await expect(flt(other, 'Dagens Plan')).toBeVisible({ timeout: 45_000 });
    for (const p of [page, other]) {
      await openTab(p, 'Indkøb');
      await expect(p.getByRole('button', { name: 'Flyt til Køleskabet' })).toBeVisible();
    }
    await Promise.all([page, other].map((p) =>
      p.getByRole('button', { name: 'Flyt til Køleskabet' }).click()));
    await expect.poll(() => names('grocery_list')).toEqual(['Juice 1']);
    // Giv den tabende transaktion tid til at prøve igen.
    await page.waitForTimeout(3000);
    expect(await names('pantry_items')).toEqual(['Mælk 2']);
  });
});
