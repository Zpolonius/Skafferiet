import { expect, type Locator, type Page } from '@playwright/test';
import { danishWeekday, type TestUser } from './emulator';
import { flt } from './fixtures';

/** Venter til Flutter har startet og tilgængelighedstræet findes. */
export async function waitForApp(page: Page): Promise<void> {
  await page.locator('flt-semantics-host').waitFor({ state: 'attached', timeout: 60_000 });
}

/** Værdien i det tekstfelt, der har fokus (undefined, hvis intet har). */
const focusedValue = (page: Page): Promise<string | undefined> =>
  page.evaluate(() => (document.activeElement as HTMLInputElement | null)?.value);

/**
 * Skriver i et Flutter-tekstfelt (fundet via dets label). Flutter flytter
 * fokus til et skjult input efter klikket; skrives der før det er sket, går
 * tastetryk tabt. Derfor venter vi på fokus, rydder feltet, skriver og
 * kontrollerer værdien — og prøver igen et begrænset antal gange.
 */
export async function typeInto(page: Page, label: string, text: string): Promise<void> {
  const field = page.getByLabel(label);
  for (let attempt = 0; attempt < 5; attempt++) {
    // Et felt, der kun har en hint-tekst, mister sin label, når det er udfyldt.
    // I et nyt forsøg kan det derfor være væk for getByLabel, men har fokus.
    if (attempt === 0 || (await field.count()) > 0) await field.click();
    const focused = await page
      .waitForFunction(
        () => {
          const a = document.activeElement;
          return !!a && (a.tagName === 'INPUT' || a.tagName === 'TEXTAREA');
        },
        undefined,
        { timeout: 5_000 },
      )
      .catch(() => null);
    if (!focused) continue;
    await page.keyboard.press('ControlOrMeta+A');
    await page.keyboard.press('Backspace');
    await page.keyboard.type(text, { delay: 20 });
    // Flutter kan nå at skrive sin egen (ældre) værdi tilbage lige efter, så
    // det første tegn forsvinder. Værdien skal derfor også holde lidt efter.
    if ((await focusedValue(page)) !== text) continue;
    await page.waitForTimeout(200);
    if ((await focusedValue(page)) === text) return;
  }
  throw new Error(`Kunne ikke skrive i feltet "${label}" (tastetryk blev ved med at gå tabt)`);
}

/** Logger ind gennem den rigtige loginskærm og venter på hjemskærmen. */
export async function login(page: Page, user: Pick<TestUser, 'email' | 'password'>): Promise<void> {
  await page.goto('/');
  await waitForApp(page);
  // Flutter læser kun tastetryk: Playwrights fill() sætter DOM-værdien uden
  // at appen opdager det, så vi klikker i feltet og skriver.
  await typeInto(page, 'E-mail', user.email);
  await typeInto(page, 'Adgangskode', user.password);
  await page.getByRole('button', { name: 'Log ind', exact: true }).click();
  await expect(flt(page, 'Dagens Plan')).toBeVisible({ timeout: 45_000 });
}

/** Går til fanen i bundmenuen (fx 'Madplan', 'Indkøb', 'Opskrifter'). */
export async function openTab(page: Page, label: string): Promise<void> {
  await page.getByRole('button', { name: label }).first().click();
}

/**
 * Vælger dagen i madplanens ugevælger. Hver dag er en knap med et skærmlæser-
 * navn som "Mandag 12. oktober" (#63), så vi finder den via dagsnavn og dato.
 */
export async function selectPlanDay(page: Page, weekdayDa: string, date: Date): Promise<void> {
  const label = new RegExp(`^${weekdayDa} ${date.getDate()}\\.`);
  await page.getByRole('button', { name: label }).first().click();
  await expect(flt(page, `${weekdayDa}ens madplan`)).toBeVisible();
}

/**
 * Faste tidspunkter til madplanstestene (uge 42). De ligger med vilje i
 * fortiden, så Firebase-tokens stadig er gyldige med det fastfrosne ur.
 */
export const THURSDAY = new Date(2026, 9, 15, 12, 0); // torsdag 15. okt. 2026
export const SATURDAY = new Date(2026, 9, 17, 12, 0); // lørdag 17. okt. 2026
export const SUNDAY = new Date(2026, 9, 18, 12, 0); // søndag 18. okt. 2026

/**
 * Fastfryser appens ur, så testen giver det samme hvilken dag og tid den køres.
 * Kald den før login, og send `now` videre til seed- og læsehjælperne.
 */
export async function pinClock(page: Page, now: Date = THURSDAY): Promise<{ now: Date; weekday: string }> {
  await page.clock.setFixedTime(now);
  return { now, weekday: danishWeekday(now) };
}

/**
 * Lader login-tokenet gælde i 7 dage på appens ur. Til tests der flytter uret
 * frem efter login: ellers er tokenet udløbet, og den første transaktion
 * fornyer det. Så genstarter Firestore sine lyttere midt i transaktionen, og
 * (sjældent, med emulatoren) når ændringen aldrig frem til dem (#72).
 * Kald den før login. (Højst 24 dage: længere kan SDK'ets setTimeout ikke
 * vente, og så fornyer det tokenet i ring.)
 */
export async function keepTokenValid(page: Page): Promise<void> {
  // Login svarer med `expiresIn`; fornyelsen lige efter login med `expires_in`.
  await page.route(/\/v1\/(accounts:signInWithPassword|token)\?/, async (route) => {
    if (route.request().method() !== 'POST') return route.continue();
    const response = await route.fetch();
    const body = await response.json();
    for (const key of ['expiresIn', 'expires_in']) {
      if (body[key]) body[key] = String(7 * 24 * 60 * 60);
    }
    await route.fulfill({ response, json: body });
  });
}

export type MealLabel = 'Morgenmad' | 'Frokost' | 'Aftensmad' | 'Snack';

/**
 * Måltidskortet på den valgte dag. Skærmlæsernavnet begynder med måltidet
 * ("Aftensmad Lasagne 450 kcal • 30 min"; tomt: "Aftensmad Tilføj aftensmad"),
 * så dagstribens og ugeoversigtens knapper, der begynder med ugedagen og også
 * nævner retten, ikke rammes. Kort med en knap i (eget måltid) er en `group`.
 */
export function mealCard(page: Page, meal: MealLabel, text: string): Locator {
  const escaped = text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const name = new RegExp(`^${meal}\\s[\\s\\S]*${escaped}`);
  return page.getByRole('button', { name }).or(page.getByRole('group', { name }));
}
