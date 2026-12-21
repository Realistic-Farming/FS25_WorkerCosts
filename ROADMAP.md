# Roadmap: FS25_WorkerCosts

> Ecosystem role: **Labor** · Part of the Realistic Farming connected suite
> Status: FILLED from the ecosystem audit/baseline.
> Forward-looking only. Shipped history lives in CHANGELOG.md and the releases.

## How to use this file
- Populate the milestones below from the audit baseline once it lands.
- Each item should be small enough to map to a `TODO.md` entry.
- Keep it honest: near-term is committed, mid-term is intended, long-term is aspirational.

## Current baseline
- Version at baseline: v2.2.2.0
- Audit reference: ecosystem-dev-tracking Point 1-7 (FS25_WorkerCosts, 2026-06-30 / 2026-07-01)
- Baseline date: 2026-07-01

## Near-term (next release cycle)
- [x] Server-authoritative wage path (Point 7): wage-charge chain gated with `getIsServer()`. DONE (8c70f45), shipped v2.2.2.2.
- [x] Monthly-salary double-charge gremlin (100d3c6): monthly-salary mode no longer double-charges wages. DONE.
- [x] Legendary tier (fast-track F1): 4th tier with the LOCKED values. DONE (d20da2f), shipped v2.2.2.2.
- [!] ProStaff modifiers (Point 5): read getWageModifier / getFatigueRecoveryBonus / getFatigueMitigation in calculateLaborCost and fatigue recovery; neutral 1.0 when ProStaff absent. Blocked on the ProStaff build (brief pulled, under re-review).
- [x] 2026-07-26 bug sweep: WC-001 / WC-002 / WC-003 fixed and merged to main.

## Mid-term (this season)
- [x] Bedrock migration: StateLedger (4328920), NetworkSync v2 (c179141), MasterHUD roster panel (4b10bd5), SettingsHub (ff35ed0). DONE, shipped v2.2.2.2, addMoney hook intact. (ESC WorkerSettingsUI removal still open.)
- [~] Companion read API: 6 functions on `workerCostsManager`. Partial: getWorkersForFarm shipped (90ce2e1); the rest pending DairyCore/ProStaff.

## Long-term / aspirational
- [x] Billing-model change: real-time to per-in-game-day billing on the day tick. DONE (0c808d1), shipped v2.2.2.2.

## Cross-mod / ecosystem dependencies
- [!] Reads ProStaff (`proStaffManager`): getLevel, getWageModifier, getFatigueRecoveryBonus, getFatigueMitigation. Pending the ProStaff build.
- [ ] Read by DairyCore (worker tier), TaxMod (wage totals), WorkplaceTriggers.
- [x] All four bedrock migrations DONE (StateLedger / NetworkSync / MasterHUD / SettingsHub), shipped v2.2.2.2.

## Deferred / parked
- Billing-model decision RESOLVED (per-in-game-day, middle path) and built; no longer parked.

## 2026-08-06 (Fred): Esc RF deep-desk door restored
- [x] When the RF Esc door is live, the Worker Manager (all four tabs: Dashboard, Wage Settings, Worker Stats, About) was unreachable without the Farm Tablet. A bottom-bar "Open Worker Manager" button (MENU_ACTIVATE) on the Esc panel now calls `g_gui:showGui("WCGui")` when `g_wcGui` is present. The button is present in every mod's RfPdaMenuPage copy so it works whether WorkerCosts hosts the Esc door or is a guest. In-game observation still pending.

## 2026-08-07 (Fred): module page dots always visible
- [x] The Esc RF module selector hid its page dots when Worker Costs or Market Dynamics was the active module. Soil and Crop Stress always showed theirs, so WC never read as the 3rd module and the left panel was inconsistent. All four RfPdaMenuPage copies now keep the dots visible (dots = N, chrome unchanged, per the esc-rf-pda umbrella brief). Built, deployed, PR open.

## 2026-10-04 (Fred): the shared RF Esc door at the suite's STOCK page set (Wizard, #147)

- [x] The four shared Esc door files (`xml/gui/RfPdaMenuPage.xml`, `src/gui/RfPdaMenuPage.lua`, `src/gui/RfEscModules.lua`, `xml/gui/rfEscProfiles.xml`) are at the set every door mod carries, byte-same in all ten (Wizard's STOCK page chain build, #147, merged at 61c11b9a): wider sheet cells, the explanation band at up to four lines, the ids and callbacks StockGuard's STOCK page uses (inert without StockGuard), the hidden ids and profiles of DairyCore's herd-advisory panel, ProStaff in the closed-module list, and Soil Fertilizer's AUTO target card kept. The same PR has `build.py` pack the mod's `textures/` folder as well.
- The door's in-game check is TESTING row 421. Docs by Fred's catch-up, on Tyson's word of 2026-10-04.

## 2026-10-05 (Fred): the Esc side panel's info box clear of the selected tab (Wizard, #149)

- [x] The shared Esc door file `xml/gui/RfPdaMenuPage.xml`, byte-same in all ten door mods (Wizard, #149, merged at 4d4d9fd6): the side info boxes (`rfSideInfoShell`, `wcSideInfoShell`, `mdSideInfoShell`, `csSideInfoShell`) take an explicit position and size, 16 px further right and 16 px narrower (384 to 368 px), so the dark box starts clear of the selected tab's lime edge and its right edge stays where it was. The side text bodies narrow by the same 16 px, to 352 px (the main side text, from 368) and 348 px (the Worker Costs and Market Dynamics side help, from 364), so the text starts 16 px further right and each line ends where it did.
- The change's in-game check is TESTING row 443. Docs by Fred's catch-up, on Tyson's word of 2026-10-05.

## 2026-10-06 (Fred): the mod's title and description readable again in every language (MAINTENANCE row 222)

- [x] `modDesc.xml`: 14 title and description lines (French, Polish, Czech, Ukrainian, Russian, German, Spanish, Italian, Portuguese) had been saved through the Windows cp1252 code page twice, so the mod manager showed garbled text such as "CoÃƒÂ»ts". Each is decoded back to the exact text the file held before the damage (it matches the file at the parent of 4b33dfb, 2026-08-10, line for line). Row 143 had repaired only the inline l10n block, which is why these were left. No other line changes; an XML comment further down keeps its old bytes, since no player sees it.

## 2026-10-08 (Fred): a joining player sees the host's Worker Costs settings (MAINTENANCE row 271)

- [x] In multiplayer, a client's Worker Costs screens (the dashboard, menu page, About, Stats, the Esc PDA page, the editing screens' current values) read the client's own settings, which the roster sync never carried, so a client showed its own file's values (the last server it quit) or the defaults. The roster snapshot now carries the five admin settings (on/off, cost mode, wage level, custom rate, monthly salary) on both wires, NetworkSync and the mod's own event; a pure client applies them; and every settings write on the host sends the sync, so a change reaches clients within about a second instead of at the next hire or fire. Notifications and Debug Mode stay each player's own. Design origin none (Bob's R-15).
- The in-game check is TESTING row 523. A client's own edit of an admin setting reverting at the next sync is MAINTENANCE row 290, next.

## 2026-10-08 (Fred): an admin's Worker Costs settings change in multiplayer reaches the server (MAINTENANCE row 290)

- [x] In multiplayer, an admin changing Worker Costs' settings on a client (the wage settings tab, the game's settings screen, the Esc PDA page, the console) changed only their own machine, and after row 271 the change reverted at the next sync. The change now goes to the server, which applies it for an admin and sends it to every player. For a player who is not an admin, the four admin options are locked in each of those screens, and the reset buttons reset only that player's own Notifications and Debug Mode. Design origin none (Bob's R-15).
- The in-game check is TESTING row 524.

## 2026-10-14 (Fred (via Desk)): keyboard defaults (Wizard, #152)

- [x] Open Worker Roster is bound to Right Ctrl + P (it was unbound; Right Shift + Q stays World Events' HUD drag). The 'workerCosts' console help names the live key (`src/utils/WcLiveKeyLabel.lua`) instead of 'ALT+H'. (Wizard's #152, merged at 79931238 on 2026-10-11, one PR of his keyboard-defaults wave.)
- The in-game check is TESTING row 542. Docs by Fred's catch-up (R-51), on Tyson's word of 2026-10-14.

## 2026-10-15 (Fred (via Desk)): the salary dialog waits until the player wakes

- [x] With one day per month the month changes at midnight, often while the player sleeps, and the salary dialog opened during sleep. The game restores normal controls on wake-up only when no dialog is on top, so after Pay or Decline the player was left with no controls (only the console). While the player sleeps the dialog is now held, and it opens on the first frame after waking. Found by Tyson in play, 2026-10-15.
- The in-game check is TESTING row 587. Design origin none.

## 2026-12-03: the night and rain premiums apply to the hours worked

- [x] The night premium (x1.25) and the rain premium (x1.15) now apply to the hours a helper works at night or in the rain. Before, the bill read the sun and the rain at midnight, when it is made, so every day was billed as night work, and the rain premium was the rain at 00:00. A helper that works only in daylight and dry weather now pays the base rate. Night work and rain work still pay the premium.
- [x] Tests: `WC-T4-premium_at_work_time_test.lua` (21 rows; 14 fail with the `development` `WorkerSystem.lua`); mutation battery `tools/test/mutate_wc_t4_premium_at_work_time.py`, 11 of 11 killed; full suite 381 rows pass.

## 2026-12-03: wages worked before midnight survive a save and load

- [x] The hours a helper worked since the last midnight are now kept when the game is saved, and billed at the next midnight after a load. Before, a save, quit and load before midnight dropped them, so that work was never billed. The wage books (the monthly salary file and the new unsettled-wages file) are now written only by the game save, not by roster commands during play, so a quit without saving cannot bill the same hours twice.
- [x] Tests: `WC-T9-save_unsettled_wages_test.lua` (22 rows); mutation battery `tools/test/mutate_wc_t9_save_unsettled_wages.py`, 11 of 11 killed (M1 is the code before this change); full suite 382 rows pass.
- [~] Not proved: multiplayer and a dedicated server.

## 2026-12-10: unpaid wages become a debt, and a farm with overdue wages cannot start new helpers (#166)

- [x] Decline on the monthly salary window no longer puts the bill back into the accrual. It makes a debt: the bill plus one late charge of 20 percent (the floor of each worker row times 1.20), once. The debt does not grow. Money does not move. Pay or Escape with less money than the bill also makes a debt, at the bill amount, with no late charge; nothing is charged and the balance does not go below zero.
- [x] After a grace of 2 game days (game calendar, counted from the day the bill was issued), the farm cannot start new helpers or hire anyone until it pays. A refused start shows the engine's own refusal ("No permission!") and our notice. This covers the H key and the job menu (the five game job classes), a direct start by a mod (it raises an error, which also stops Courseplay's job class), AutoDrive's Start button, and hires. Warnings show the day before and on the block day. A helper at work finishes its job; a looping Deliver or Load and Deliver job ends at the end of its loop. Work that never ends (an AutoDrive loop with no limit, an AutoDrive combine unloader, the base game conveyor job) runs on until the player stops it: Worker Costs writes no other mod's state.
- [x] Pay the debt with the Pay button in the roster panel or the console command `WorkerCostsPayDebt` (all or nothing). The salary window and the Esc page show the amount owed and the block day. Monthly Salary off keeps the debt. The debt is saved in its own file (`workerWageDebt.xml`). An older save with an unpaid part gets a debt due on the day of the load. `getPayrollObligations` lists the debt as due now. The guide and the mod description say the new rule; eight new texts in all 26 languages (written without a native check).
- [x] Multiplayer: only the farm of the machine that runs the game can owe (single player, or the listen host's own farm). A dedicated server pays every bill when it is made, as before.
- [x] Tests: `WC-166-unpaid_wages_debt_test.lua` (194 rows; 28 fail with the `development` sources, which have none of the debt methods); mutation battery `tools/test/mutate_wc_166_unpaid_wages_debt.py`, 43 of 43 killed; `tools/test/l10n-debt-keys.mjs` (8 keys, 26 languages, same placeholders); full suite 597 rows pass.
- [~] Not proved: multiplayer (a listen host with a client on the host's farm is refused by a debt only the host sees, by design for now); a looping job reaching its loop end in game; a debt that moves to another farm (a host that changes farm frees the old farm's debt).

## 2026-12-10: helpers bill the operating hour (the clock only)

- [x] A helper job is billed for each real hour that it runs (the operating hour), no longer 0.5 hours for each game day. The bill is still made at midnight on the game calendar. Before, the same job cost more at every higher time scale although the vehicle works the same real time. Decided for AI helper usage only (Realistic-Farming/FS25_TimeGuard#11, Worker Costs #165); what a player or a farm earns or pays per game hour stays on the game calendar.
- [x] Tests: `WC-165-operating_hour_test.lua` (19 rows; 16 fail with the `development` `WorkerSystem.lua`); five rows of `RSF-F282-backwards_clock_test.lua` changed (a clock set by the console is no work); mutation battery `tools/test/mutate_wc165_operating_hour.py`, 15 of 15 killed.
- [ ] Not decided and not in this change: the wage level, overtime, AutoDrive billing and which jobs are free.

## 2026-12-10: NPC Favor's own jobs are not billed

- [x] A neighbour's field work from NPC Favor runs as an AI job on a real farm (it borrows the farm so that the job can own the field) and sets its own price getter on the job to 0. That only stopped the game's own fee. Worker Costs bills by the job's farm, so the borrowed farm paid wages for the neighbour's work. Such a job is not billed now. A job class priced at 0 for another reason (Courseplay at a 0% wage) is still billed.
- [x] Tests: `WC-NPC-own_jobs_not_billed_test.lua` (15 rows; 9 fail with the `development` `WorkerSystem.lua`, and the rest stops on a Lua error); mutation battery `tools/test/mutate_npc_own_jobs.py`, 13 of 13 killed.

## 2026-12-07: the Per Hectare cost mode is removed (#167)

- [x] Hourly is the only cost mode. Per Hectare charged nothing: it read the worked area from `job:getLastHa()`, which no FS25 job has, and Worker Costs still dropped the game's own helper fee. A change to it just before midnight also made the day's hourly wages free.
- [x] A save that had Per Hectare loads as Hourly, with one log line and one notice. The next settings save writes Hourly. No screen shows the Cost Mode row any more (Wage Settings tab, General Settings, the Realistic Farming page, SettingsHub). The console command `WorkerCostsSetCostMode` stays and changes nothing.
- [x] Tests: `WC-T2-remove_per_hectare_test.lua` (40 rows; 29 fail with the `development` code); MAINT-271, MAINT-290 and WC-T4 reworked; mutation battery `tools/test/mutate_wc_t2_remove_per_hectare.py`, 26 of 26 killed; full suite 445 rows pass.
- [x] In game, single player: `development` 9 passed and 9 failed, this change 18 of 18 (the Realistic Farming page built by another suite mod) and 17 of 17 (built by Worker Costs alone).
- [~] Not proved: multiplayer and a dedicated server.

## 2026-12-06: a listen server bills the helpers of every farm (#163)

- [x] On a listen server (a player hosts, others join), the AI helpers of the farms other than the host's farm cost nothing: the mod removed the game's helper fee for every farm but billed only the host's farm. Each farm's helpers are now billed to that farm, daily or monthly. Another farm's helper is billed with no roster level or fatigue (the roster binds only the host's helpers there; a dedicated server binds every farm's). Single player and a dedicated server are unchanged.
- [x] What the host sees stays the host's farm: the worker list, the Month figure, the HUD notices and the salary dialog. In monthly mode another farm's part is paid when the bill is made (its players see no dialog), and a Decline of the host's farm is a debt like any farm's (the bill plus one 20 percent late charge, no second 20 percent on the next bill); only a Decline that no farm can owe (the host's player changed farm while the dialog waited) keeps the next-bill 20 percent, for the farm that declined. A listen host does not bill a job under the id of a farm that does not exist.
- [x] Tests: `WC-T1-listen_server_farms_test.lua` (84 rows; 33 fail with the `development` `WorkerSystem.lua`); mutation battery `tools/test/mutate_wc_t1_listen_server_farms.py`, 28 of 28 killed; full suite 487 rows pass.
- [~] Not proved: a real multiplayer session with a second player (one machine only). The in-game test forces a listen-host-like state in single player.

## 2026-12-13: the roster wage line names the skill cut and the fatigue surcharge

- [x] The worker file in the roster showed "Wage $25 -> $32 /h (+$7 skill)" for a tired Novice. Skill (the worker level) only lowers the rate; the extra was the fatigue surcharge. A rested Experienced worker below the base rate got no reason at all. The line now shows both parts with their sign, for example "(skill -$2, fatigue +$7)". The rates shown and the money charged do not change.
- [x] Tests: `WC-wage-surcharge_label_entry_test.lua` (18 rows; 13 fail with the `development` panel); mutation battery `tools/test/mutate_wc_wage_surcharge_label.py`, 14 of 14 killed; full suite 562 rows pass.
- [~] Not proved: in game (the line is panel text; the in-game harness cannot judge a drawn panel), multiplayer.

## 2026-12-19: overtime is removed (R-155, decided on #165)

- [x] The pay pipeline had a daily overtime step: the part of a helper's day above 8 counted hours billed at x1.5. The counter ran on the game clock (half an hour per game day), so it passed 8 only when the clock jumped 16 or more days inside one frame (a console set, a mod, a far sleep skip). Then every operating hour of that settlement paid up to 50 percent more. The step, its two constants and the counter are gone. The level discount, the fatigue surcharge, the night and rain premiums and the ProStaffCoOp factor are unchanged. A save of the older build with an overtime counter in `workerUnsettledWages.xml` still loads; the counter is not read, and a new save does not write one.
- [x] Tests: `WC-155-no_overtime_test.lua` (15 rows; 9 fail with the `development` `WorkerSystem.lua`); mutation battery `tools/test/mutate_wc155_no_overtime.py`, 12 of 12 killed; full suite 597 rows pass.

## 2026-12-21: the monthly salary test command is removed, and a wage book that fails to save no longer stops the game save (#172)

- [x] `WorkerCostsTestMonthlySalary` is removed. It wrote two fake workers into the real wage book under keys the book does not use (the book is `monthlyCosts[farmId][workerKey]`), so every reader of the book raised "attempt to index a number value" until the game was loaded again. It also ran the real month-end billing (it freezes the real accrual into a bill), which is why it is removed and not moved behind debug mode. Nothing referenced it.
- [x] `WorkerManager:saveWageBooks` saves the monthly book and the unsettled wages one at a time and logs a failure instead of rethrowing it. It runs inside the career save hook, which the engine calls without a pcall (`SavegameController.lua:397`), so a raise there ended the rest of the game save. A book that failed is not written that save; the other one is.
- [x] Tests: `WC-172-wage_book_save_guard_test.lua` (39 rows; 19 fail with the `development` sources); mutation battery `tools/test/mutate_wc172_wage_book_save_guard.py`, 11 of 11 killed; full suite 636 rows pass.
- [~] Not proved: in game. What the engine does after an error in the hook is read from its scripts, not observed. The roster save in the same hook (`saveWorkerData`) is still not guarded.

## 2026-12-21: hire and fire check the farm's hire right (#173)

- [x] On the server, both routes (`WCWorkerCommandEvent:run` and the NetworkSync bridge's `chargedFarm`) now ask the engine's own rule, `FSBaseMission:getHasPlayerPermission`, for `Farm.PERMISSION.HIRE_ASSISTANT` after the farm check (new `WorkerManager.senderMayHire` and `WorkerManager.connectionOfUser`). A member the farm manager has not given the right can no longer spend the farm's money on signing costs and severance. A connection that does not resolve is refused, because the engine answers TRUE for a nil connection.
- [x] The Esc page (`WcRfPdaGuest`) hides Hire and Fire from a player without the right, and a click from one does nothing (`WorkerManager.localPlayerMayHire`, which another mod can also call on the manager). The host's roster panel is unchanged: it works only on the server or in single player, where the player always holds the right.
- [x] Tests: `WC-173-hire_fire_permission_test.lua` (65 rows, both routes end to end through the real transports; 33 rows fail with the `development` sources and 3 groups cannot run there); `engine_permission_model.lua` (the engine's rule, ported from `FSBaseMission.lua:2072`) is now part of `MAINT-117`'s world, whose rows are unchanged; mutation battery `tools/test/mutate_wc173_hire_fire_permission.py`, 22 of 22 killed; full suite 662 rows pass.
- [~] Not proved: in game, a real multiplayer session with a member who lacks the right.
- [ ] The Farm Tablet Personnel app is in its own repo and still shows Hire and Fire to every member; it can ask `mgr:localPlayerMayHire()`. Assign, unassign, Trusted and the pool refresh carry no farm and no right (the roster is one server-wide list); that is a decision, not part of this change.

## 2026-12-21: assign, unassign, Trusted and the pool refresh check the farm's hire right

- [x] On the server, both routes (`WCWorkerCommandEvent:run` and the NetworkSync bridge's `chargedFarm`) now ask for the sender's farm and the farm's hire right for all six roster commands, not only hire and fire. Before this, any member of any farm, a spectator included, could pin a worker to a vehicle, take the pin off, flip the Trusted flag or run the pool rotation. New `WorkerManager.commandNeedsHireRight` says which commands are asked about, and `WorkerManager.commandRefusalLabel` words the refusal line.
- [x] The roster stays one shared list that every farm draws from: no per-worker farm, no model change and no save migration. The right that decides is the sender's own farm's, so a member of any farm who holds that farm's hire right can manage the shared roster.
- [x] No change to the interface in this repo: the host's roster panel works only on the server or in single player, where the player always holds the right, and the Esc page has no assign, Trusted or refresh control.
- [x] Tests: `WC-roster_actions_permission_test.lua` (81 rows, both routes end to end through the real transports; 35 rows fail with the `development` sources); mutation battery `tools/test/mutate_wc_roster_actions_permission.py`, 14 of 14 killed. The ten benches that load a changed file pass (369 rows); the whole suite was not rerun.
- [~] Not proved: in game, a real multiplayer session with a member who lacks the right.
- [ ] The Farm Tablet Personnel app is in its own repo and still offers assign, unassign and the pool refresh to every member (`PersonnelApp.lua:177`, `:193` and `:247`); it can ask `mgr:localPlayerMayHire()`.

## 2026-12-21: the console roster commands go through the command channel

- [x] `WorkerCostsAssign`, `WorkerCostsUnassign` and `WorkerCostsFire` looked the worker up in this machine's own roster and changed it directly (a fire also charged the severance), without the command channel the roster panel, the Esc page and the Personnel app use. They never asked for a farm or the farm's hire right, and on a client, whose own roster is empty, they only ever answered "No worker with id=N". They now read the worker from the roster snapshot (the live roster on the host or in single player, the host's mirror on a client) and send the change through `assignWorker`, `unassignWorker` and `fireWorker`.
- [x] On the host or in single player the change applies at once, with the same answers as before. On a client a player without the farm's hire right is told so at the console and nothing is sent, a request that does go says it was sent and not that it worked, and the server checks the right again on both routes.
- [x] Tests: `WC-console_roster_commands_test.lua` (48 rows, from the console through both real transports to the server's roster; 24 fail with the `development` sources); mutation battery `tools/test/mutate_wc_console_roster_commands.py`, 12 of 12 killed. The benches that load or sit beside the changed file pass (305 rows); the whole suite was not rerun.
- [~] Not proved: in game, a real multiplayer session.
- [ ] `WorkerCostsHire` already used the command API, but it reads the recruit pool from this machine's own roster object, which on a client is not the host's pool, so a name lookup there does not match the host's candidates. Not part of this change.
