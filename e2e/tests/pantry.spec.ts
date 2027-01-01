import { test, expect, flt } from '../helpers/fixtures';
import { readCollection, seedHousehold, setDoc } from '../helpers/emulator';
import { login, typeInto, waitForApp } from '../helpers/app';

/** Køleskabet (#78) gennem de rigtige firestore.rules. */
test('Køleskabet: tilføj, læg sammen, se andres live, fjern og fortryd', async ({ page }) => {
  const user = await seedHousehold();
  const path = `households/${user.householdId}/pantry_items`;
  const amounts = async () =>
    (await readCollection(path)).map((i) => `${i.name} ${i.quantity} ${i.unit}`).sort();

  await login(page, user);
  await page.getByRole('button', { name: /^Køleskabet/ }).click();
  await expect(flt(page, 'Køleskabet er tomt')).toBeVisible();

  await typeInto(page, 'Tilføj til Køleskabet', '2 l mælk');
  await page.keyboard.press('Enter');
  await expect.poll(amounts).toEqual(['Mælk 2 l']);
  await typeInto(page, 'Tilføj til Køleskabet', '1 l Mælk');
  await page.keyboard.press('Enter');
  await expect.poll(amounts).toEqual(['Mælk 3 l']);

  // Et andet medlem tilføjer en vare, mens skærmen er åben.
  await setDoc(`${path}/other`, {
    name: 'Smør', quantity: '250', unit: 'g', category: 'Mejeri', createdAt: 1, updatedAt: 1,
  });
  await expect(page.getByRole('button', { name: 'Fjern Smør' })).toBeVisible();

  await page.getByRole('button', { name: 'Fjern Smør' }).click();
  await expect.poll(amounts).toEqual(['Mælk 3 l']);
  await page.getByRole('button', { name: 'Fortryd' }).click();
  await expect.poll(amounts).toEqual(['Mælk 3 l', 'Smør 250 g']);

  // Som at lukke og åbne appen.
  await page.reload();
  await waitForApp(page);
  await expect(page.getByRole('button', { name: 'Fjern Mælk' })
    .or(page.getByRole('button', { name: /^Køleskabet.*2 varer hjemme/ }))).toBeVisible({ timeout: 45_000 });
});
