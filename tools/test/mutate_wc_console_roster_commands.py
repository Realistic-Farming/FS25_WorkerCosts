#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The console commands WorkerCostsAssign, WorkerCostsUnassign and WorkerCostsFire: does the bar catch the wrong versions?

Each mutant is a plausible wrong version of src/settings/WorkerSettingsGUI.lua and must send
WC-console_roster_commands_test.lua RED. Every edit asserts it landed by exact occurrence count. Restore is
proved by sha256 of the file touched. A mutant that does not apply aborts. A stale .bak means an earlier run
died mid-mutant: restore it by hand first.

Only the named bar can see these edits, so each mutant runs that one bar through a filtered copy of
run-tests.mjs (the testFiles line is replaced by the one-bar list; the copy is removed in `finally`), not the
whole suite.

Run from tools/test:  python3 mutate_wc_console_roster_commands.py   (--list prints ids; --only M1,M3 runs some)
"""
import hashlib, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
BAR = "WC-console_roster_commands_test.lua"
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
GUI = os.path.join(ROOT, "src", "settings", "WorkerSettingsGUI.lua")
FILES = (GUI,)
RUNNER = os.path.join(HERE, "run-tests.mjs")
FILTERED = os.path.join(HERE, "run-tests.console-roster.mjs")
TEST_FILES_LINE = 'const testFiles = readdirSync(LUA_DIR).filter((f) => f.endsWith("_test.lua")).sort();'

GUARD = "    if not WorkerManager.localPlayerMayHire() then\n        return NO_HIRE_RIGHT\n    end\n"
FIRE = "    mgr:fireWorker(uuid)\n"
ASSIGN = "    mgr:assignWorker(uuid, uniqueId)\n"
UNASSIGN = "    mgr:unassignWorker(uuid)\n"
SNAP = "local function snapshotWorker(mgr, uuid)\n"
ONSERVER = "g_currentMission:getIsServer() == true"

M = [
 ("M1", "assign edits this machine's roster directly, not through the command API",
  [(GUI, ASSIGN, "    mgr.workerRoster:assignVehiclePersistent(uuid, uniqueId)\n")]),
 ("M2", "unassign edits this machine's roster directly",
  [(GUI, UNASSIGN, "    mgr.workerRoster:unassignPersistent(uuid)\n")]),
 ("M3", "fire removes the worker from this machine's roster directly",
  [(GUI, FIRE, "    mgr.workerRoster:removeWorker(uuid)\n")]),
 ("M4", "assign has no check for the hire right at the console",
  [(GUI, GUARD + ASSIGN, ASSIGN)]),
 ("M5", "unassign has no check for the hire right at the console",
  [(GUI, GUARD + UNASSIGN, UNASSIGN)]),
 ("M6", "fire has no check for the hire right at the console",
  [(GUI, GUARD + FIRE, FIRE)]),
 ("M7", "the worker is looked up in this machine's own roster (empty on a client)",
  [(GUI, SNAP, SNAP + "    do return mgr.workerRoster:getWorker(uuid) end\n")]),
 ("M8", "the host is taken for a client (its answers say a request was sent)",
  [(GUI, ONSERVER, "g_currentMission:getIsServer() ~= true")]),
 ("M9", "a client's answer claims the worker was pinned",
  [(GUI, 'string.format("Pin request sent for', 'string.format("Pinned for')]),
 ("M10", "assign sends an empty vehicle id",
  [(GUI, ASSIGN, '    mgr:assignWorker(uuid, "")\n')]),
 ("M11", "unassign sends the wrong worker",
  [(GUI, UNASSIGN, "    mgr:unassignWorker(0)\n")]),
 ("M12", "fire sends the wrong worker",
  [(GUI, FIRE, "    mgr:fireWorker(0)\n")]),
]

def sha(p):
    return hashlib.sha256(open(p, "rb").read()).hexdigest()

def make_filtered():
    src = open(RUNNER, encoding="utf-8", newline="").read()
    if src.count(TEST_FILES_LINE) != 1:
        print("the runner's testFiles line is not as expected, abort"); sys.exit(2)
    sel = 'const testFiles = ["%s"];' % BAR
    open(FILTERED, "w", encoding="utf-8", newline="").write(src.replace(TEST_FILES_LINE, sel))

def run():
    r = subprocess.run(["node", os.path.basename(FILTERED)], cwd=HERE, capture_output=True, text=True)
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
    for p in FILES:
        if os.path.exists(p + ".bak"):
            print("stale .bak next to", os.path.basename(p), ", restore by hand"); return 2
    base = {p: sha(p) for p in FILES}
    killed = survived = 0
    make_filtered()
    try:
        failed0, _ = run()
        if failed0 != 0:
            print("the bar is not green before mutating:", failed0); return 2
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
                if texts[path] == src:
                    print(mid, "EDIT CHANGED NOTHING, abort"); return 2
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
    finally:
        if os.path.exists(FILTERED):
            os.remove(FILTERED)
    print("%d killed, %d survived, of %d" % (killed, survived, killed + survived))
    return 0 if survived == 0 else 1

sys.exit(main())
