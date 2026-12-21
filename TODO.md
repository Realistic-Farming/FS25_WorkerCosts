# TODO: FS25_WorkerCosts

> Ecosystem role: **Labor** · Part of the Realistic Farming connected suite
> Status: FILLED from the ecosystem audit/baseline, kept current.
> Convention: `[ ]` open · `[~]` in progress · `[x]` done · `[!]` blocked. Newest at the top of each section.

## From the ecosystem audit (Arissani)
- [x] Fast-track F1: Legendary (Level 4) tier with locked values (XP 400, wage factor 0.85, hire 120h, severance factor 2.5). DONE (d20da2f), shipped in v2.2.2.2.
- [x] Point 7: wage-charge chain gated to the server. DONE (8c70f45), shipped in v2.2.2.2.
- [!] Point 5: wire ProStaff modifiers into calculateLaborCost + fatigue recovery. Blocked on ProStaff (brief pulled, under re-review).
- [x] Billing model decided + built: per-in-game-day billing (middle path), replacing the real-time interval. DONE (0c808d1), shipped in v2.2.2.2.

## Bugs
- [x] Monthly-salary double-charge (100d3c6): monthly-salary billing mode no longer charges wages twice. This is the ledger's WorkerCosts monthly double-charge gremlin (WorkerSystem.lua), closed.
- [x] CRITICAL (MP): the wage-charge chain ran ungated on every peer; now server-gated. FIXED (8c70f45), shipped in v2.2.2.2. (Point 7 / F15-F19 class.)
- [x] Design flag resolved: real-time billing replaced by per-in-game-day billing, coherent with the onDayChange cost systems. DONE (0c808d1).
- [x] G2: the addMoney fallback heuristic tightened. DONE (8c70f45).
- [x] Legendary surcharge-DISPLAY fix: the roster estimate no longer surcharges Legendary workers (matches the authoritative charge). DONE (b84728f), shipped in v2.2.2.2.
- [x] WC-001 / WC-002 / WC-003: additional WorkerCosts bugs fixed in 2026-07-26 bug sweep, merged to main.

## Features / enhancements
- [~] Legendary tier DONE (d20da2f). The 6-function companion read API is partial: getWorkersForFarm shipped (90ce2e1); the rest pending the DairyCore/ProStaff builds.

## Cross-mod integration
- [x] Bedrock bridges built, delegate-when-present: StateLedger workerData + hireHallCore (4328920), MasterHUD roster panel (4b10bd5), NetworkSync v2 first dual-consumer (c179141), SettingsHub (ff35ed0). Shipped in v2.2.2.2. (Removing the ESC WorkerSettingsUI is still open.)
- [ ] Reads ProStaff `proStaffManager` (pending ProStaff). Read by DairyCore, TaxMod, WorkplaceTriggers.
- [x] KEEP the addMoney MoneyType.AI suppression hook (permanent; must survive any restructuring).

## Docs / localization
- [ ] Keep all 26 languages in step for any new setting.
- [ ] Update README/version on each release.

## Esc deep-desk door (2026-08-06)
- [x] Add "Open Worker Manager" button to the Esc RF panel so all four Worker Manager tabs open without the Farm Tablet. DONE in code, deployed. In-game observation pending.

## Blocked / waiting on
- [x] Billing-model decision RESOLVED: per-in-game-day (middle path), built (0c808d1).
- [!] ProStaff modifier wiring (Point 5) waits on the ProStaff build (brief pulled, under re-review).

## Esc panel buttons UI fixes (2026-08-07)
- [x] Bottom-bar buttons were disabled while the Esc menu is paused (InGameMenu sets paused=true; TabbedMenu keeps a button clickable only with showWhenPaused). Fixed on every custom button.
- [x] Help / Rotation Planner / Field Detail / Worker Manager callbacks now resolve Soil and WorkerCosts classes cross-mod via g_currentMission (the door is built by whichever mod loads first, and FS25 mod envs are per-mod). Deployed and verified in-game.
- [x] Help button shows only on the Soil module; other modules show Back only.

## Module page dots always visible (2026-08-07)
- [x] The Esc RF module page dots were hidden while Worker Costs or Market Dynamics was active, so WC never read as the 3rd module. All four RfPdaMenuPage copies now keep them visible. Built, deployed, PR open.

## 2026-10-04 (Fred): the shared RF Esc door (Wizard, #147)

- [x] The four shared door files at the suite's STOCK page set, byte-same in all ten door mods; StockGuard's STOCK page chrome inert without StockGuard; the herd-advisory panel hidden. `build.py` packs `textures/` too.
- [~] In game (owed): TESTING row 421.

## 2026-10-05 (Fred): the Esc side panel's info box (Wizard, #149)

- [x] The side info boxes start clear of the selected tab; text bodies 352 and 348 px wide, so line length and the right edge are unchanged; byte-same in all ten door mods.
- [~] In game (owed): TESTING row 443.

## 2026-10-06 (Fred): modDesc.xml encoding repair (MAINTENANCE row 222)

- [x] 14 garbled title and description lines decoded back to the text already decided; nothing else touched.
- [~] In game (owed): TESTING row 481.

## 2026-10-08 (Fred): admin settings reach clients (MAINTENANCE row 271)

- [x] `src/WorkerManager.lua`: `getServerSnapshot` carries `settings` (the five admin keys, raw); `applyClientSnapshot` applies them on a pure client by raw assignment (`SYNCED_SETTINGS`), no setters, no save; `onSettingsSaved` sends the roster sync on the server once the mission has started, never while shutting down (`delete` sets `_shuttingDown`). `src/settings/Settings.lua`: `save` calls it, the one choke point every writer passes through. `src/integrations/WorkerNetworkSyncBridge.lua`: the aggregate carries the settings (17 to 22 values, FULL and delta). `src/WCNetworkEvents.lua`: `WCRosterSyncEvent` carries them field for field. Bar `MAINT-271-settings_reach_clients_test.lua`; battery `tools/test/mutate_maint271.py`, 8 of 8.
- [~] In game (owed): TESTING row 523.
- [ ] MAINTENANCE row 290: a client's admin edits reach the server (next).

## 2026-10-08 (Fred): a client admin's edits reach the server (MAINTENANCE row 290)

- [x] `src/WorkerManager.lua`: `onSettingsSaved` on a pure client sends the admin keys changed since the last snapshot (`_adminEditsSinceSnapshot`, nothing with no snapshot); `applySettingsFromNetwork` validates (`SETTING_CHECKS`), applies through the setters and saves. `src/integrations/WorkerNetworkSyncBridge.lua`: the `WorkerCosts_SetSettings` action (adminOnly) and `sendSettings`. `src/WCNetworkEvents.lua`: `WCSettingsChangeEvent` (master-user gate, a refusal answered with the snapshot) and `WCNetwork_SendSettings`. `src/settings/Settings.lua`: `canEditAdminSettings` and `resetForUser`. The admin lock in `WCWageSettingsFrame`, `WorkerSettingsUI` (which now refreshes at every later open) and `WcRfPdaGuest`; the four user-facing resets call `resetForUser`. Bar `MAINT-290-client_admin_edits_test.lua`; battery `tools/test/mutate_maint290.py`, 21 of 21.
- [~] In game (owed): TESTING row 524.

## 2026-10-14 (Fred (via Desk)): keyboard defaults (Wizard, #152)

- [x] `modDesc.xml`: WC_OPEN_ROSTER on Right Ctrl + P; `src/settings/WorkerSettingsGUI.lua` reads the live key through `src/utils/WcLiveKeyLabel.lua` (new, sourced in `src/main.lua`).
- [ ] Known MINOR from the review: with Open Worker Roster unbound, the console line may read '(or press Unbound)'; TESTING row 542 asks for the exact wording.
- [~] In game (owed): TESTING row 542.

## 2026-10-15 (Fred (via Desk)): salary dialog held during sleep

- [x] `src/WorkerSystem.lua`: `WorkerSystem.isPlayerSleeping()` (`g_sleepManager:getIsSleeping()`); `showSalaryDialog` stores the bill in `deferredSalaryDialog` while asleep; `update` shows it on the first awake frame, before its enabled/initialized early return.
- [x] Bar `WC-sleep-salary_dialog_entry_test.lua` (32 rows; development fails 8, S1 and S2).
- [~] In game (owed): TESTING row 587.

## 2026-12-03: the night and rain premiums apply to the hours worked

- [x] `src/WorkerSystem.lua`: `update` samples the night and rain factor of each frame while a helper works and accrues `workerPremiumHours` (and `workerPremiumHectares`) next to the hours; `processWorkerPayments` passes the averaged factor to `calculateLaborCost` (new `workTimeFactor` argument) on the active and the dismissed path; the per-hectare estimate prices area already worked at its own factor. New `src/WorkerWagePremiums.lua` (sourced in `src/main.lua`) holds `_presentWorkTimeFactor`, `_accruedWorkTimeFactor`, `_isNight` and `_isBadWeather`.
- [x] Bar `WC-T4-premium_at_work_time_test.lua`; battery `tools/test/mutate_wc_t4_premium_at_work_time.py`, 11 of 11.
- [ ] A clock set forward in one frame (console or script) puts the whole jump on the factor of the moment it lands on. Sleep advances in many frames, so it is not affected.
- [ ] The premium values are not saved, like the hours themselves (the unsettled-wages fix saves both).

## 2026-12-03: wages worked before midnight survive a save and load

- [x] New `src/WorkerUnsettledWages.lua` (sourced in `src/main.lua`): `save` writes `workerUnsettledWages.xml` on every game save (zero rows when nothing is owed); `load` (server only, once a session) restores each row under a key `saved:<day>:<minute>:<n>`, applies the MP-to-SP farm map, and keeps the row's overtime counter. `src/WorkerSystem.lua`: the dismissed-worker path uses the restored counter and shows no "Job Complete" notice for a restored row. `src/WorkerManager.lua`: new `saveWageBooks` (monthly file and unsettled file) called only from the career-save hook; `saveWorkerData` no longer writes the monthly file.
- [x] Bar `WC-T9-save_unsettled_wages_test.lua`; battery `tools/test/mutate_wc_t9_save_unsettled_wages.py`, 11 of 11.
- [ ] Restored rows are priced without the helper's skill factor (no job object), like dismissed rows today.
- [ ] The dashboard estimate does not show restored rows until they are billed at midnight.

## 2026-12-10: unpaid wages become a debt (#166)

- [x] New `src/WorkerWageDebt.lua` (sourced in `src/main.lua`): the debt book `WorkerSystem.wageDebt[farmId] = { owed, dueDay }`, `getWageDebt`, `addWageDebt`, `isWageBlocked`, `payWageDebt`, `tickWageDebt` (warnings, adoption of an old unpaid part), `saveWageDebt` and `loadWageDebt` (`workerWageDebt.xml`, written by `WorkerManager:saveWageBooks`, read after the monthly state), and the block: wrappers on `getIsStartable` of the five game job classes, on `getIsLooping` of AIJobDeliver and AIJobLoadAndDeliver, on `AISystem:startJob` (raises an error), and on `ADInputManager:input_start_stop` (installed when AutoDrive's class exists). Each wrapper reads the live system through `g_WorkerManager`, and an engine class is patched once per session.
- [x] `src/WorkerSystem.lua`: `declineMonthlySalary` and `paySalaryBill` make the debt (a part of another farm still returns to the accrual with the old next-bill 20%); `pendingSalary.issuedDay`; the debt line on the salary window; the payroll reader. `src/WorkerManager.lua`: `_doHire` refuses a blocked farm. Roster panel Pay button, `WorkerCostsPayDebt`, and the owed line on the Esc page.
- [x] Bar `WC-166-unpaid_wages_debt_test.lua`; battery `tools/test/mutate_wc_166_unpaid_wages_debt.py`, 43 of 43; `tools/test/l10n-debt-keys.mjs`. The `--!load:` lines of the other bars that load `WorkerSystem.lua` now also load `WorkerWageDebt.lua`.
- [~] In game (owed): TESTING row for this change; the Pay button and the owed line on the Esc page are drawn UI that the bar does not draw.
- [ ] Each farm's own debt in multiplayer (a later proposal): a host that changes farm frees the old farm's debt; a client player on the host's farm is refused by a debt only the host sees.
- [ ] AutoDrive's own `startAutoDrive` (a dispatch or a script, not the Start button) is not guarded; neither is a drive that Courseplay hands to AutoDrive.
- [ ] The notices of the debt are not gated by the Notifications setting (a refusal must say why); the older notices in `WorkerSystem.lua` are still hard-coded English (WC-T11).

## 2026-12-10: helpers bill the operating hour (the clock only)

- [x] `src/WorkerSystem.lua`: `consumeOperatingMs` reads real ms from `g_currentMission.time` (unscaled, frozen while paused); `update` accrues `workerHours` and `workerPremiumHours` in operating hours; the estimate projects `24 / time scale` hours for a whole game day. Settlement stays at midnight.
- [ ] Overtime: the daily counter (`workerDailyHours`) keeps the old game-day scale on purpose, so it does not start to fire. With real hours the 8 hour limit would start to fire at low time scales..
- [ ] Unsettled hours saved by an older version keep their old meaning (hours in the old unit) until the next midnight bills them.
- [ ] XP and fatigue of the roster are counted in real hours already (`WorkerJobTracker`), so they already use this unit.

## 2026-12-10: NPC Favor's own jobs are not billed

- [x] `src/WorkerSystem.lua`: `WorkerSystem._isNpcFreeJob(job)` (a getter set on the job object, `rawget`, that returns a number of 0 or less); `getActiveWorkers` skips such a job, so billing, the estimate and the screens agree.
- [x] Bar `WC-NPC-own_jobs_not_billed_test.lua`; battery `tools/test/mutate_npc_own_jobs.py`, 13 of 13.
- [ ] `WorkerJobTracker` still binds a roster worker to an NPC job, so that worker gains XP and fatigue unpaid. Not part of this fix.
- [ ] The free job is found by its shape (a getter on the job object). A marker set by NPC Favor would be sturdier, but needs both mods to change together.

## 2026-12-07: the Per Hectare cost mode is removed (#167)

- [x] `src/settings/Settings.lua`: `setCostMode` stores 1 for any value; `getCostModeName` returns "Hourly"; `validateSettings` moves a saved 2 to 1 with one log line and a flag (not saved); `takePerHectareMigration` and `perHectareRemovedText` (key `wc_notice_per_hectare_removed`). `src/WorkerSystem.lua`: hourly price only, the hectare tables and their accrual removed, the one notice after the enabled check; `calculateLaborCost` keeps its argument slot (ignored). `src/WorkerUnsettledWages.lua`: no hectare values written; an area-only row is dropped with a log line. `src/WorkerManager.lua`: the snapshot carries `costMode` 1, `isHourly` true and "Hourly"; the server accepts only 1 from a client.
- [x] Writers: the Wage Settings tab (option and section removed from the layout), `WorkerSettingsUI` (no row), `WcRfPdaGuest` (the row of the shared page hidden and the four rows under it moved up), the console command, `SettingsHubBridge` (row removed). Text: guide, help, About, README, l10n keys of the mode removed.
- [x] Bar `WC-T2-remove_per_hectare_test.lua`; battery `tools/test/mutate_wc_t2_remove_per_hectare.py`, 26 of 26; the WC-T4, WC-T9 and MAINT-290 batteries updated for the new lines.
- [~] In game (multiplayer, dedicated server): not run.
- [ ] The shared `RfPdaMenuPage.xml` (11 suite mods) still declares the Cost Mode row; remove it in the next coordinated update of that page. Card A keeps its height, so one free row is at its foot.

## 2026-12-06: a listen server bills the helpers of every farm (#163)

- [x] New `src/WorkerListenHost.lua` (sourced in `src/main.lua`): `_billsEveryFarm` (`missionDynamicInfo.isMultiplayer` on the server), `_isListenHost`, `_listenHostBillsFarm` (the farm must exist), `_isShownFarm`, `_isPaidWithoutDialog`, `_declinePenaltyApplies`, `_payPartsWithoutDialog`. `src/WorkerSystem.lua`: `getActiveWorkers(forBilling)`; `update` and `processWorkerPayments` bill every farm on a multiplayer server; the screens keep the local farm; host-only notices and Month figure; the monthly bill pays other farms' parts when it is made; the dialog lists unpaid parts with each part's own penalty; `declinedFarmId` (the farm whose rows the Decline returned) and each part's `penaltyApplied` saved in `workerMonthlySalary.xml`; `remapMergedFarms` moves the declining farm. `src/WorkerJobTracker.lua`: comment only.
- [x] Bar `WC-T1-listen_server_farms_test.lua`; battery `tools/test/mutate_wc_t1_listen_server_farms.py`, 28 of 28.
- [~] Multiplayer with a second player (owed): a listen host, a client of farm 2 with a helper, daily and monthly mode.
- [ ] A client of another farm sees the host farm's synced figures (Month, estimate), as before; its farm's money falls with no notice to its players, as on a dedicated server.
- [ ] On a listen host the job tracker binds roster workers only for the host's farm, so another farm's helper bills with no roster level or fatigue (a dedicated server binds every farm's helpers).

## 2026-12-13: the roster wage line names the skill cut and the fatigue surcharge

- [x] `src/gui/WCRosterPanel.lua` `drawDetailPane`: the wage line splits `effRate - baseRate` into a skill part (`baseRate x LEVEL_WAGE_FACTOR[level] - baseRate`) and a fatigue part (`effRate` minus that levelled rate), from the snapshot fields a client also has. Each rate is cut to whole money as `formatMoney` prints it, with a tenth of a cent of tolerance for the float32 copies a client gets, so the parts add up to the rates shown.
- [x] Bar `WC-wage-surcharge_label_entry_test.lua`; battery `tools/test/mutate_wc_wage_surcharge_label.py`, 14 of 14.
- [~] In game: open the roster, select a tired Novice and a rested Experienced worker, read the wage line (not run).
- [ ] `WorkerSystem:calculateLaborCost` multiplies by `0.8 + skill x 0.4` from `worker.job:getSkillLevel()`. No `getSkillLevel` exists in the FS25 game scripts, so that factor never applies. Its own item.

## 2026-12-19: overtime is removed (R-155, decided on #165)

- [x] `src/WorkerSystem.lua`: `OVERTIME_HOURS`, `OVERTIME_MULT`, `workerDailyHours` and the `dailyHours` argument of `calculateLaborCost` are removed (the work-time factor is now the fifth argument). `consumeInGameMs` is still called each frame: its rewind guard and log line belong to RSF-F282, and nothing bills from its result.
- [x] `src/WorkerUnsettledWages.lua`: the save no longer writes `#dailyHours`; the load does not read it.
- [x] `src/gui/WcGuideDialog.lua`: the guide no longer lists overtime under "What makes a bill bigger".
- [x] Bar `WC-155-no_overtime_test.lua`; battery `tools/test/mutate_wc155_no_overtime.py`, 12 of 12.

## 2026-12-21: the monthly salary test command is removed; the wage book saves are guarded (#172)

- [x] `src/settings/WorkerSettingsGUI.lua`: `WorkerCostsTestMonthlySalary` and its handler are removed.
- [x] `src/WorkerManager.lua` `saveWageBooks`: each wage book is saved inside its own pcall; a failure logs one error that names the book and carries the cause.
- [x] Bar `WC-172-wage_book_save_guard_test.lua`; battery `tools/test/mutate_wc172_wage_book_save_guard.py`, 11 of 11.
- [~] In game not tested.
- [ ] `saveWorkerData` (the roster save) runs in the same hook with no pcall. Not part of this change.

## 2026-12-21: hire and fire check the farm's hire right (#173)

- [x] `src/WorkerManager.lua`: `senderMayHire(connection, farmId)` (server, fails closed), `connectionOfUser(userId)` and `localPlayerMayHire()` (client).
- [x] `src/WCNetworkEvents.lua` and `src/integrations/WorkerNetworkSyncBridge.lua`: the right is asked after the farm check, on both routes.
- [x] `src/gui/WcRfPdaGuest.lua`: Hire and Fire are hidden from a player without the right, and their clicks do nothing.
- [x] Bar `WC-173-hire_fire_permission_test.lua`; fixture `engine_permission_model.lua`; battery `tools/test/mutate_wc173_hire_fire_permission.py`, 22 of 22.
- [~] In game and multiplayer not tested.
- [ ] Farm Tablet's Personnel app (another repo) should hide Hire and Fire with `mgr:localPlayerMayHire()`.
- [ ] Assign, unassign, Trusted and the pool refresh check no farm and no right. Not part of this change.

## 2026-12-21: assign, unassign, Trusted and the pool refresh check the farm's hire right

- [x] `src/WorkerManager.lua`: `commandNeedsHireRight(action)` and `commandRefusalLabel(action)`.
- [x] `src/WCNetworkEvents.lua` and `src/integrations/WorkerNetworkSyncBridge.lua`: the sender's farm and the hire right are asked for all six roster commands, on both routes.
- [x] Bar `WC-roster_actions_permission_test.lua`; battery `tools/test/mutate_wc_roster_actions_permission.py`, 14 of 14.
- [~] In game and multiplayer not tested.
- [ ] Farm Tablet's Personnel app (another repo) should hide assign, unassign and the pool refresh with `mgr:localPlayerMayHire()`.

## 2026-12-21: the console roster commands go through the command channel

- [x] `src/settings/WorkerSettingsGUI.lua`: `consoleCommandAssign`, `consoleCommandUnassign` and `consoleCommandFire` read the worker from the roster snapshot and call the manager's command API; a client without the hire right is told at the console.
- [x] Bar `tools/test/lua/WC-console_roster_commands_test.lua` (48 rows), battery `tools/test/mutate_wc_console_roster_commands.py` (12 of 12).
- [~] In game and multiplayer not tested.
- [ ] `WorkerCostsHire` looks up the recruit pool on this machine's own roster object, not the host's pool. Not part of this change.
