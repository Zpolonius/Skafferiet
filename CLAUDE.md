# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

```bash
flutter pub get                                          # Install dependencies
flutter run                                             # Run the app
flutter test                                            # Run all tests
flutter test test/features/grocery_list_test.dart       # Run a single test file
flutter analyze                                         # Static analysis
dart format .                                           # Format code
dart run build_runner build --delete-conflicting-outputs  # Regenerate Riverpod/codegen files
flutterfire configure                                   # Reconfigure Firebase
cd rules_test && npm install && npm test                # Test firestore.rules against the emulator (needs Java 21+)
tool/e2e.sh                                             # E2E: Flutter web + Playwright mod Firebase-emulatorer (Java 21+, se docs/E2E.md)
firebase deploy --only firestore:rules,storage          # Deploy rules (project comes from .firebaserc)
```

After any change to `firestore.rules`, run the rules tests in `rules_test/` and add a test for the new rule.

After adding or modifying any `@riverpod`-annotated provider, run `build_runner` to regenerate `.g.dart` files.

## Architecture

**Feature-sliced layout**: `lib/features/<feature>/` — each feature owns its provider(s) and screen(s) side by side. Shared widgets live in `lib/shared/widgets/`. Domain models, services, providers, and theme live in `lib/core/`.

**State management (Riverpod v2)**:
- `AsyncNotifier` for Firestore-backed data (recipes, grocery list, meal plan).
- `StateNotifier` / `StateProvider` for local/ephemeral UI state (auth, week offset, selected day).
- Providers are in `*_provider.dart` files co-located with their feature.

**Navigation (GoRouter)**:
- Configured in `lib/main.dart` with a `StatefulShellRoute` for 5 bottom tabs, in branch order: Meal Plan (`/meal-plan`), Grocery (`/grocery`), Home (`/`), Recipes (`/recipes`), Board (`/board`). Home is the raised centre button. The bar is `shared/widgets/app_nav_bar.dart`; each `AppNavDestination.branchIndex` must match the branch order.
- `/login` sits outside the shell. `/profile` hangs off Home.
- Recipe sub-routes: `/recipes/create`, `/recipes/:id`.

**Firestore data model**:
- All user data is scoped to a `householdId` — collections are `households` (with subcollections `grocery_list`, `meal_plans`, `recurring_items`, `pantry_items`, `pantry_state`), `recipes`, `invitations`, `users`, `join_codes`.
- Joining a household requires proof the rules can check: the joiner writes `joinedWith: {type: 'code'|'invite', id}` in the same batch as adding themselves to `members`. Codes live in `join_codes/{code}` (10 chars, expire). See `HouseholdNotifier._switchHousehold`.
- Membership changes go through `HouseholdNotifier._commitMembershipChange` (pass `householdIdAfter`). Leaving gives the user a fresh household in the same batch; a sole member cannot leave. Removing a member also deletes the household's `join_codes` (members may list them by `householdId`). A user who gets `permission-denied` on their household (removed) is given a fresh household and a `HouseholdState.notice`, shown app-wide via the `ScaffoldMessenger` key in `main.dart`.
- Household dialogs shared by the profile and `/profile/household` live in `features/profile/household_dialogs.dart`; the onboarding pickers reused by `/profile/preferences` in `features/onboarding/household_setup_widgets.dart`. Sending, listing and cancelling invitations is `InvitationService` (`features/profile/invitation_service.dart`); accepting one is a membership change and stays in `HouseholdNotifier`.
- Firebase Auth error codes are translated in one place, `features/auth/auth_error_messages.dart`; pass `overrides` for wording specific to one screen. Login never says whether the e-mail exists.
- `users/{uid}.householdId` may only point at a household the user is a member of; only members can read a household.
- Account deletion (`features/profile/account_deletion_service.dart`) runs the cleanup client-side in a fixed order; `rules_test/` mirrors the same queries. Call `HouseholdNotifier.pauseForAccountDeletion()` first, or deleting the profile triggers auto-creation of a new household.
- The privacy policy text lives in `features/legal/privacy_policy_content.dart`; after editing it run `dart run tool/export_privacy_policy.dart` (a test compares it to `docs/PRIVACY_POLICY.md`). Publisher contact details are in `core/app_info.dart`.
- `GroceryItem` has a `source` field (`'manual'`, `'meal_plan'`, `'recipe'` or `'recurring'`) to distinguish origin; recurring ones also carry `recurringId`.
- The field on top of the grocery list (`QuickAddField`) both searches and adds: `GroceryScreen` owns the controller and filters the list across categories (`features/grocery/grocery_search.dart`), history suggestions only show when no unchecked item on the list matches. Enter adds only when no unchecked item matches (otherwise it just closes the keyboard), an item already on the list can't be added twice from the field, and every add has an undo (`GroceryListNotifier.addItemWithUndo`) that also rolls back `item_history`.
- Adding an item that is already unchecked on the grocery list merges into that line (#75): `GroceryListNotifier.addItems` (`addItem` is a one-item call) writes one batch, using `mergedGroceryQuantity` (`features/grocery/grocery_merge.dart` on top of `mergedQuantity`; checked and recurring lines never merge). Adds are queued and read the local cache; a `not-found` commit (line deleted elsewhere) is retried once from the server. Undo subtracts only what was added (`groceryUndo`). Recipes must use `addItems`, not a loop. "Overfør til indkøb" (`MealPlanNotifier.transferToShoppingList`, #76) merges the same way through `addItemsCounted`, which also returns new/updated line counts and reads the list itself when it isn't loaded; the notifier ignores a double tap on the same week.
- **Standardvarer** (#74): `core/data/grocery_catalog.dart` holds ~330 common items so a new household gets suggestions. `blendWithCatalog` adds those whose `itemHistoryKey` isn't in the history (`ItemHistoryEntry.fromCatalog`, always ranked after history, no ×, never `known`; removing a history item that is also a standard item shows "Forslag nulstillet"). Units follow "3 løg" -> 3 stk, so never g/ml. The grocery quick-add and add-sheet read `knownItemsProvider`, which leaves the catalogue out while the history is unknown (loading/failed), so a stored category is never overwritten; the pantry and edit dialogs use `itemHistoryProvider`. Nothing is written until an item is used.
- **Fast genkøb** (`lib/features/grocery/recurring/`): `households/{id}/recurring_items` holds items re-added on a fixed interval (every 1–4 weeks on the household's `shoppingWeekday`, or monthly on a fixed date). There is no backend — `RecurringAutoAdder` (wraps the shell in `main.dart`) adds due items when the app opens/resumes and at midnight, one day before the shopping date, in a Firestore transaction with a deterministic grocery doc ID (`rec_<id>_<date>`) so two devices can't duplicate. Skipped if the previous one is still unchecked. "Gentag automatisk" in "Tilføj vare" also puts the item on the list at once, in the same batch and with the same ID, and schedules the next one a period later (`scheduleWhenAddedNow`; creating from Faste varer still plans ahead). Date maths is pure and tested in `core/services/recurring_schedule.dart`; dates are stored as `yyyy-MM-dd` strings.
- **Køleskabet** (`lib/features/pantry/`, `/pantry` under Home, opened from a card on Home): `households/{id}/pantry_items` holds what the household has at home (`name`, `quantity`, `unit`, `category`, `createdAt`, `updatedAt`; limits in `PantryItemLimits` **and** `firestore.rules`). Adding merges into a line with the same name and unit when both quantities are numbers (`mergedQuantity` in `core/services/item_merge.dart`, the shared rule for merging equal items), read from the local cache so it works offline. It only **reads** `item_history`, so what is at home never changes the grocery suggestions. Writes are never awaited in the UI (`pantry_actions.dart`); failures show a SnackBar.
- **Flyt til Køleskabet** (`lib/features/pantry/pantry_transfer.dart`, button in `move_to_pantry_bar.dart` on the grocery list when something is checked): moves checked groceries to `pantry_items` in one transaction that re-reads them, so two phones can't count an item twice. `nonFoodGroceryCategory` (Husholdning) is only removed from the list. `PantryTransfer.undo` restores the grocery docs and subtracts exactly what was added. Needs a connection (transactions don't work offline).
- **Madplanen trækkes fra Køleskabet** (#83): there is no backend, so `MealDeductionRunner` (inside `DayRollover` in `main.dart`) subtracts planned recipes' full ingredient amounts the first time someone opens the app after the day. `MealDeductionService.run` (`features/pantry/meal_deduction.dart`) does it in one transaction that also moves `pantry_state/meals.through` (last day taken), so two phones can't subtract twice; a missing doc means "start now", so older days are never subtracted, and at most 14 days are caught up. The same doc lists the dishes (`meals`) shown by `MealDeductionCard` on Home, each with Fortryd. The maths is pure, in `core/services/pantry_deduction.dart` (converts g/kg and ml/cl/dl/l/tsk/spsk; other unit mismatches are left alone and shown).
- `MealSlot` holds either a linked `Recipe` reference or a `directEntry` string. Slot keys are `breakfast|lunch|dinner|snack` (`core/models/meal_type.dart`) — pass `MealType.key` to `updateSlot`, never the Danish label.
- `users/{uid}.mealTypes` is a **personal** view filter: which meals that user sees in the meal plan, home screen and add-sheets (missing = all; 1–4 keys, enforced in `firestore.rules`). Read via `HouseholdState.mealTypes`, set via `HouseholdNotifier.setMealTypes`. It never deletes plan data, and "Overfør til indkøb" still transfers every slot since the list is shared. New users pick them in onboarding step 2; `completeOnboarding` saves everything in one batch (the first meal goes in `firstMealFor`) and holds back the user snapshot until the server answers.
- Storage is one `meal_plans/{Monday yyyy-MM-dd}` doc per Monday-week with Danish day-name keys. The household's `mealPlanStartWeekday` (1–7, missing = Monday; Profil → Præferencer → "Madplanen starter", validated in `firestore.rules`, read via `HouseholdState.planStartWeekday` / `planStartWeekdayProvider`) decides which day the **plan week** shown in the app starts on; a non-Monday start spans two docs, which `MealPlanNotifier` listens to and merges by day name. Every date → (doc, day name) goes through `locate(date)` in `core/services/meal_plan_dates.dart` (also `planWeekStart`, `planSources`, `planWeekDayNames`, `planWeekNumber`) — pass its `weekId` to `updateSlot`/`restoreSlot`, never assume the plan week is one doc. `WeeklyMealPlan.id`/`WeekSlots.weekId` is the plan week's first date. Week maths goes through `core/services/week_dates.dart` and `meal_plan_dates.dart` (calendar arithmetic, ISO week numbers, DST-safe) — never `Duration(days: …)`. `todayProvider` (`meal_plan_provider.dart`, read from `clockProvider`) is the only "today" for meal-plan weeks; `DayRollover` (`features/meal_plan/day_rollover.dart`, inside `RecurringAutoAdder` in `main.dart`) refreshes it on resume and just after midnight. Don't call `DateTime.now()` for week maths. Copying last week (`MealPlanNotifier.copyWeek`) never overwrites a filled slot; its undo clears exactly the copied slots (`core/services/week_copy.dart`).
- The bulletin board (`/board` tab, `lib/features/board/`) stores notes in `households/{id}/board_notes`. `BoardNote` is a sealed class (`TextNote`, `PhotoNote`, `ChecklistNote`); the provider only knows the abstract `BoardRepository` (`core/services/board_repository.dart`), so tests use `FakeBoardRepository`. Limits live in `BoardNoteLimits` **and** `firestore.rules` — change both.
- **Deling af opskrifter** (#51): `recipes/{id}.visibility` is `'household'` (default, also when missing) or `'public'` (readable by every signed-in user). Only the creator may publish (rules); anyone in the household may unshare, and a creator who left may unshare via `RecipesNotifier.stopSharing`. `authorName` (creator's first name via `authorFirstName`, never an e-mail or reserved word) is stored only while shared, so `users` stays closed; `copiedFrom` marks copies; `titleLower` powers prefix search. The Opskrifter tab has a Vores/Fællesskab filter: Vores is `recipesProvider` (own household + global recipes with `householdId: null`, so the meal-plan picker never sees community recipes), Fællesskab is `communityRecipesProvider` (paged 20, `visibility == 'public'`, needs the composite indexes in `firestore.indexes.json` — the emulator does not enforce them; deploy with `firebase deploy --only firestore:indexes`). Another household's recipe is never referenced by the meal plan: use `RecipesNotifier.copyToHousehold` (dedupes on `copiedFrom`). Account deletion removes the user's own public recipes first (`createdBy == uid && visibility == 'public'`); the creator may delete them even after leaving the household.
- **Rapportering, blokering og moderation** (#52, App Store 1.2): `reports/{recipeId}_{uid}` (`reason` is one of `offensive|spam|wrong_info|copyright|other`, `comment` ≤ 500; one per user per recipe, a new report overwrites; only the reporter can read/delete it; the recipe must be public and from another household) — written by `ModerationService` (`core/services/moderation_service.dart`), read back by `reportedRecipeIdsProvider`, which hides the recipe in Fællesskab. Blocks live in the owner-only subcollection `users/{uid}/blocked_authors/{authorUid}` (`name`, `blockedAt`), **not** on the `users` doc, because household members can read that; `blockedAuthorIdsProvider` + `withoutModerated` filter Fællesskab and its search client-side (saved copies are untouched). Profil → Blokerede brugere (`/profile/blocked-users`) undoes it. Account deletion removes both (`_deleteModerationData`, mirrored in `rules_test/recipe_moderation.test.js`). **Admin procedure:** review `reports` in the Firebase console and remove a recipe by setting `visibility: 'hidden'` on it (admin SDK/console only — rules never let a client set or change `hidden`, so the creator cannot re-publish it, not even via the "former creator unshare" path). A hidden recipe stays readable/editable by its household (badge "Fjernet fra Fællesskab af en moderator", share switch disabled, the edit screen sends `hidden` unchanged); others can't `get` it and the existing `visibility == 'public'` query and indexes never return it. **Read rule (#54):** a recipe must carry `householdId` (a string, or `null` for global recipes) — the rule has no clause for a missing field, otherwise unfiltered list queries leak other households' private recipes (`rules_test/recipe_read_leak*.test.js`). A hidden recipe left behind by a member who has since left the household is not removed by account deletion; it is treated like the household's own recipes (stated in the privacy policy). Rules can't stop a creator from re-publishing the same content as a new recipe — hide that one too, or act on the account.
- `Recipe.calories` is **per serving** (the meal plan sums it per day). Optional `servings`, `protein`/`carbs`/`fat` (g per serving) and `nutritionFromIngredients`. Each `Ingredient` may carry `nutrition` per 100 g/ml; `core/services/nutrition_calculator.dart` sums it for units convertible to g/ml (`core/models/recipe_units.dart`). Limits are enforced in `firestore.rules`.

**Theme**:
- "Kitchen Harmony" design system — spec in `design/kitchen_harmony/DESIGN.md`, screen mockups in `design/*/screen.png`. Always use `context.colors` / `context.text` (`core/theme/theme_context.dart`, shorthand for `Theme.of(context).colorScheme` / `.textTheme`); never hard-code colours or call `GoogleFonts` in widgets.
- `AppTheme` maps every Material 3 text role and colour role (incl. `surfaceContainer*` and `*Fixed`) to the tokens, so any role is safe to use. `test/core/app_theme_test.dart` checks this.
- `test/design_system_test.dart` fails if any file in `lib/` (except `app_theme.dart`/`app_colors.dart`) uses `Colors.*` (other than `transparent`), `Color(0x…)`, `AppColors.*` or `GoogleFonts.*`.
- Settings-style screens use `SectionTitle`, `SettingsGroup`, `SettingsTile` and `showResultSnackBar` from `shared/widgets/settings_list.dart`.
- Primary: `#0F5238` (dark green), Secondary: `#895100` (brown). Fonts: Plus Jakarta Sans (headlines), Be Vietnam Pro (body).

## Firebase

- Firebase project ID: `siet-8630a`. Platforms: Android, iOS, Web.
- `.firebaserc` sets `siet-8630a` as the default project, so `firebase` CLI commands work without `--project`. In a checkout without that file (older branches), add `--project siet-8630a`.
- `lib/firebase_options.dart` is auto-generated and git-ignored — regenerate with `flutterfire configure`.
- `android/app/google-services.json` is git-ignored too. Both files are therefore **absent in a fresh clone and in every git worktree**, and Android builds fail until they are copied in from the main checkout.
- Auth, Firestore, and Storage are all in use.

## Release builds

- Release is minified with R8 — rules in `android/app/proguard-rules.pro`. Verify a minified build actually runs before shipping; a successful build does not prove the app works.
- Signing reads `android/key.properties` (git-ignored). Without it, release falls back to debug keys and prints a warning that `flutter build` hides unless you pass `--verbose`. Check the artifact instead: `apksigner verify --print-certs <apk>`.
- Full guide: `docs/SIGNING.md`.

## Dark mode

Not implemented — there is no `darkTheme`, no `ThemeMode` and no toggle. Note that `AppColors` holds 47 hardcoded light `static const` values, and 220 widget call sites read them directly instead of going through the theme, so a toggle alone would change almost nothing. See `docs/DARK_MODE.md` before starting.

## Testing

Tests live in `test/features/`. Uses `mocktail` for mocks and `riverpod_test` for provider testing. Mock classes cover Firestore, FirebaseAuth, and document/collection references.

**CI** (`.github/workflows/ci.yml`) runs `flutter analyze`, `flutter test` and the rules tests as three parallel jobs on every PR and on push to `main`. The Flutter version is pinned there (`FLUTTER_VERSION`) — bump it when you upgrade locally, and keep `pubspec.lock` in sync (`--enforce-lockfile`). `lib/firebase_options.dart` is stubbed by `tool/ci_firebase_stub.sh`; never commit real keys. E2E does not run in CI.

## Localization

The app defaults to Danish (`da_DK`). UI strings are in Danish.
