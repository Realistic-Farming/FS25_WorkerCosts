#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The hire right on assign, unassign, Trusted and the pool refresh: does the bar catch the wrong versions?

Each mutant is a plausible wrong version of src/WorkerManager.lua (which commands are asked about, and what a
refusal says), src/WCNetworkEvents.lua (the own-event route) or src/integrations/WorkerNetworkSyncBridge.lua
(the NetworkSync route) and must send WC-roster_actions_permission_test.lua RED. Every edit asserts it landed by
exact occurrence count. Restore is proved by sha256 of every file touched. A mutant that does not apply aborts.
A stale .bak means an earlier run died mid-mutant: restore it by hand first.

Only the named bar can see these edits, so each mutant runs that one bar through a filtered copy of
run-tests.mjs (the testFiles line is replaced by the one-bar list; the copy is removed in `finally`), not the
whole suite.

Run from tools/test:  python3 mutate_wc_roster_actions_permission.py   (--list prints ids; --only M1,M3 runs some)
"""
import hashlib, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
BAR = "WC-roster_actions_permission_test.lua"
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
WM = os.path.join(ROOT, "src", "WorkerManager.lua")
EV = os.path.join(ROOT, "src", "WCNetworkEvents.lua")
BR = os.path.join(ROOT, "src", "integrations", "WorkerNetworkSyncBridge.lua")
FILES = (WM, EV, BR)
RUNNER = os.path.join(HERE, "run-tests.mjs")
FILTERED = os.path.join(HERE, "run-tests.roster-actions.mjs")
TEST_FILES_LINE = 'const testFiles = readdirSync(LUA_DIR).filter((f) => f.endsWith("_test.lua")).sort();'

EV_GATE = "if WorkerManager.commandNeedsHireRight(self.action) then"
EV_CHECK = "if not WorkerManager.senderMayHire(connection, senderFarm) then"
LABEL_ROSTER = 'return "manage workers"'
NEEDS = ("    return action == WCCommand.HIRE or action == WCCommand.FIRE or action == WCCommand.ASSIGN\n"
         "        or action == WCCommand.UNASSIGN or action == WCCommand.SET_TRUSTED or action == WCCommand.REFRESH_POOL")
ASSIGN_GATE = "        if chargedFarm(userId, nil, WCCommand.ASSIGN) == nil then return end\n"
UNASSIGN_GATE = "        if chargedFarm(userId, nil, WCCommand.UNASSIGN) == nil then return end\n"
TRUSTED_GATE = "        if chargedFarm(userId, nil, WCCommand.SET_TRUSTED) == nil then return end\n"
REFRESH_GATE = "        if chargedFarm(userId, nil, WCCommand.REFRESH_POOL) == nil then return end\n"

M = [
 ("M1", "the own-event route asks the right only for hire and fire (the old gate)",
  [(EV, EV_GATE, "if (self.action == WCCommand.HIRE or self.action == WCCommand.FIRE) then")]),
 ("M2", "the predicate leaves assign out",
  [(WM, NEEDS, NEEDS.replace(" or action == WCCommand.ASSIGN\n        or action == WCCommand.UNASSIGN", "\n        or action == WCCommand.UNASSIGN"))]),
 ("M3", "the predicate leaves unassign out",
  [(WM, NEEDS, NEEDS.replace(" or action == WCCommand.UNASSIGN or action == WCCommand.SET_TRUSTED", " or action == WCCommand.SET_TRUSTED"))]),
 ("M4", "the predicate leaves Trusted out",
  [(WM, NEEDS, NEEDS.replace(" or action == WCCommand.SET_TRUSTED or action == WCCommand.REFRESH_POOL", " or action == WCCommand.REFRESH_POOL"))]),
 ("M5", "the predicate leaves the pool refresh out",
  [(WM, NEEDS, NEEDS.replace(" or action == WCCommand.SET_TRUSTED or action == WCCommand.REFRESH_POOL", " or action == WCCommand.SET_TRUSTED"))]),
 ("M6", "the own-event route asks the engine only for hire and fire (the farm check stays on all six)",
  [(EV, EV_CHECK, 'if WorkerManager.commandRefusalLabel(self.action) == "hire or fire" and not WorkerManager.senderMayHire(connection, senderFarm) then')]),
 ("M7", "the NetworkSync assign handler does not check",
  [(BR, ASSIGN_GATE, "")]),
 ("M8", "the NetworkSync unassign handler does not check",
  [(BR, UNASSIGN_GATE, "")]),
 ("M9", "the NetworkSync Trusted handler does not check",
  [(BR, TRUSTED_GATE, "")]),
 ("M10", "the NetworkSync pool refresh handler does not check",
  [(BR, REFRESH_GATE, "")]),
 ("M11", "the NetworkSync assign handler only needs a user, not a farm or the right",
  [(BR, ASSIGN_GATE, "        if userId == nil then return end\n")]),
 ("M12", "a refusal of a roster command is logged as a hire or fire refusal",
  [(WM, LABEL_ROSTER, 'return "hire or fire"')]),
 ("M13", "the own-event route asks the right for the wire's farm, not the sender's",
  [(EV, EV_CHECK, "if not WorkerManager.senderMayHire(connection, self.farmId) then")]),
 ("M14", "the own-event route asks the engine with no connection",
  [(EV, EV_CHECK, "if not WorkerManager.senderMayHire(nil, senderFarm) then")]),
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
