#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The wage book save guard and the removed console command: does the bar catch the wrong versions?

Each mutant is a plausible wrong version of src/WorkerManager.lua (saveWageBooks) or
src/settings/WorkerSettingsGUI.lua (the console command) and must send
WC-172-wage_book_save_guard_test.lua RED. Every edit asserts it landed by exact occurrence count. Restore is
proved by sha256 of every file touched. A mutant that does not apply aborts. A stale .bak means an earlier run
died mid-mutant: restore it by hand first. The whole suite runs once per mutant (run-tests.mjs); only the
named bar's result is read.

Run from tools/test:  python3 mutate_wc172_wage_book_save_guard.py   (--list prints ids; --only M1,M3 runs some)
"""
import hashlib, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
BAR = "WC-172-wage_book_save_guard_test.lua"
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
WM = os.path.join(ROOT, "src", "WorkerManager.lua")
GUI = os.path.join(ROOT, "src", "settings", "WorkerSettingsGUI.lua")

MONTHLY_PCALL = "local ok, err = pcall(ws.saveMonthlyState, ws, missionInfo)"
UNSET_PCALL = "ok, err = pcall(WorkerUnsettledWages.save, ws, missionInfo)"
MONTHLY_LOG = 'Logging.error("[Worker Costs] The monthly wage book was not saved: %s", tostring(err))'
UNSET_LOG = 'Logging.error("[Worker Costs] The unsettled wages were not saved: %s", tostring(err))'
SERVER = ("    if self.workerSystem and g_currentMission and g_currentMission:getIsServer() then\n"
          "        -- Each book is saved on its own")
MONTHLY_REG = ('addConsoleCommand("WorkerCostsMonthlySalary", "Enable/disable monthly salary dialog (true/false)", '
               '"consoleCommandSetMonthlySalary", self)')
REMOVED_REG = ('    addConsoleCommand("WorkerCostsTestMonthlySalary", "Trigger monthly salary dialog right now (for testing)", '
               '"consoleCommandTestMonthlySalary", self)')
SHOW = "function WorkerSettingsGUI:consoleCommandShowSettings()"

M = [
 ("M1", "the monthly book is saved without a pcall again",
  [(WM, MONTHLY_PCALL, "ws:saveMonthlyState(missionInfo); local ok, err = true, nil")]),
 ("M2", "the unsettled wages are saved without a pcall again",
  [(WM, UNSET_PCALL, "WorkerUnsettledWages.save(ws, missionInfo); ok, err = true, nil")]),
 ("M3", "a monthly book failure is swallowed without a log",
  [(WM, MONTHLY_LOG, "-- silent")]),
 ("M4", "an unsettled wages failure is swallowed without a log",
  [(WM, UNSET_LOG, "-- silent")]),
 ("M5", "a monthly book failure is logged as a warning, not an error",
  [(WM, MONTHLY_LOG, MONTHLY_LOG.replace("Logging.error", "Logging.warning"))]),
 ("M6", "the unsettled wages are skipped when the monthly book failed",
  [(WM, UNSET_PCALL, "if ok then ok, err = pcall(WorkerUnsettledWages.save, ws, missionInfo) end")]),
 ("M7", "the cause is dropped from the monthly book error",
  [(WM, MONTHLY_LOG, MONTHLY_LOG.replace("tostring(err))", '"")'))]),
 ("M8", "a client saves the wage books too (the server gate is dropped)",
  [(WM, SERVER, SERVER.replace("g_currentMission and g_currentMission:getIsServer() then", "g_currentMission then"))]),
 ("M9", "the command is registered again, without its handler",
  [(GUI, MONTHLY_REG, MONTHLY_REG + "\n" + REMOVED_REG)]),
 ("M10", "the command's handler is back, unregistered",
  [(GUI, SHOW, 'function WorkerSettingsGUI:consoleCommandTestMonthlySalary()\n    return "x"\nend\n\n' + SHOW)]),
 ("M11", "the error text is joined to the message with .., so a raise that is a table breaks the log",
  [(WM, MONTHLY_LOG, 'Logging.error("[Worker Costs] The monthly wage book was not saved: " .. err)')]),
]

def sha(p):
    return hashlib.sha256(open(p, "rb").read()).hexdigest()

def run():
    r = subprocess.run(["node", "run-tests.mjs"], cwd=HERE, capture_output=True, text=True)
    out = r.stdout + r.stderr
    m = BAR_RE.search(out)
    return (int(m.group(3)) if m else None), out

def main():
    only = []
    if "--list" in sys.argv:
        for i, d, _ in M: print(i, d)
        return 0
    if "--only" in sys.argv:
        only = sys.argv[sys.argv.index("--only") + 1].split(",")
    for p in (WM, GUI):
        if os.path.exists(p + ".bak"):
            print("stale .bak next to", os.path.basename(p), ", restore by hand"); return 2
    base = {p: sha(p) for p in (WM, GUI)}
    failed0, _ = run()
    if failed0 != 0:
        print("the bar is not green before mutating:", failed0); return 2
    killed = survived = 0
    for mid, desc, edits in M:
        if only and mid not in only: continue
        texts = {}
        for path, needle, rep in edits:
            src = texts.get(path)
            if src is None:
                src = open(path, encoding="utf-8", newline="").read()
            nl = "\r\n" if "\r\n" in src else "\n"
            needle = needle.replace("\n", nl)
            rep = rep.replace("\n", nl)
            if src.count(needle) != 1:
                print(mid, "ANCHOR APPLIES", src.count(needle), "TIMES in", os.path.basename(path), ", abort"); return 2
            texts[path] = src.replace(needle, rep)
        for p in texts:
            shutil.copy2(p, p + ".bak")
        try:
            for p, t in texts.items():
                open(p, "w", encoding="utf-8", newline="").write(t)
            failed, out = run()
        finally:
            for p in texts:
                shutil.move(p + ".bak", p)
        for p in base:
            if sha(p) != base[p]:
                print("RESTORE FAILED", os.path.basename(p)); return 2
        red = failed is None or failed > 0
        print(("KILLED  " if red else "SURVIVED"), mid, desc, "(failed rows: %s)" % failed)
        killed += red; survived += (not red)
    print("%d killed, %d survived, of %d" % (killed, survived, killed + survived))
    return 0 if survived == 0 else 1

sys.exit(main())
