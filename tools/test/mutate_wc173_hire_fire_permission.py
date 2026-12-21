#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The hire right on hire and fire: does the bar catch the wrong versions of the fix?

Each mutant is a plausible wrong version of src/WorkerManager.lua (the server's and the client's question),
src/WCNetworkEvents.lua (the own-event route), src/integrations/WorkerNetworkSyncBridge.lua (the NetworkSync
route) or src/gui/WcRfPdaGuest.lua (the Esc page) and must send WC-173-hire_fire_permission_test.lua RED.
Every edit asserts it landed by exact occurrence count. Restore is proved by sha256 of every file touched.
A mutant that does not apply aborts. A stale .bak means an earlier run died mid-mutant: restore it by hand
first. The whole suite runs once per mutant (run-tests.mjs); only the named bar's result is read.

Run from tools/test:  python3 mutate_wc173_hire_fire_permission.py   (--list prints ids; --only M1,M3 runs some)
"""
import hashlib, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
BAR = "WC-173-hire_fire_permission_test.lua"
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
WM = os.path.join(ROOT, "src", "WorkerManager.lua")
EV = os.path.join(ROOT, "src", "WCNetworkEvents.lua")
BR = os.path.join(ROOT, "src", "integrations", "WorkerNetworkSyncBridge.lua")
PDA = os.path.join(ROOT, "src", "gui", "WcRfPdaGuest.lua")
FILES = (WM, EV, BR, PDA)

NIL_GUARD = ("    if connection == nil then return false end\n"
             "    local m = g_currentMission")
SERVER_ASK = "pcall(m.getHasPlayerPermission, m, hirePermission(), connection, farmId)"
CLIENT_ASK = "pcall(m.getHasPlayerPermission, m, hirePermission())"
STRICT = "return ok and allowed == true"
NO_ENGINE_SERVER = ('    if m == nil or type(m.getHasPlayerPermission) ~= "function" then return false end\n'
                    "    local ok, allowed = pcall(m.getHasPlayerPermission, m, hirePermission(), connection, farmId)")
NO_ENGINE_CLIENT = ('    if m == nil or type(m.getHasPlayerPermission) ~= "function" then return true end')
CLIENT_RAISE = ("    if not ok then return true end\n"
                "    return allowed ~= false")
EV_CHECK = "if not WorkerManager.senderMayHire(connection, senderFarm) then"
BR_CHECK = "if not WorkerManager.senderMayHire(connection, farmId) then"
BR_LOOKUP = "local connection = WorkerManager.connectionOfUser(userId)"
ON_FIRE = "        local on = mayHire and snap ~= nil and w ~= nil and w.uuid ~= nil"
ON_HIRE = "        local on = mayHire and snap ~= nil and recruits[s] ~= nil"
H_GUARD = 'or r == nil or not localMayHire() then'
F_GUARD = 'or w == nil or w.uuid == nil or not localMayHire() then'
LOCAL_MAY = "    return WorkerManager.localPlayerMayHire() ~= false"

M = [
 ("M1", "the server asks even with no connection (the nil guard is gone, the engine answers TRUE)",
  [(WM, NIL_GUARD, "    local m = g_currentMission")]),
 ("M2", "the server asks for another right",
  [(WM, SERVER_ASK, 'pcall(m.getHasPlayerPermission, m, "buyVehicle", connection, farmId)')]),
 ("M3", "the server does not pass the farm on",
  [(WM, SERVER_ASK, "pcall(m.getHasPlayerPermission, m, hirePermission(), connection)")]),
 ("M4", "the server does not pass the connection on (the engine answers TRUE)",
  [(WM, SERVER_ASK, "pcall(m.getHasPlayerPermission, m, hirePermission(), nil, farmId)")]),
 ("M5", "any answer that is not false is a yes",
  [(WM, STRICT, "return ok and allowed ~= false")]),
 ("M6", "an engine call that raises is a yes",
  [(WM, STRICT, "return (not ok) or allowed == true")]),
 ("M7", "no engine call is a yes",
  [(WM, NO_ENGINE_SERVER, NO_ENGINE_SERVER.replace("then return false end", "then return true end", 1))]),
 ("M8", "the own-event route does not check the right",
  [(EV, EV_CHECK, "if false then")]),
 ("M9", "the NetworkSync route does not check the right",
  [(BR, BR_CHECK, "if false then")]),
 ("M10", "the own-event route asks for the farm on the wire, not the sender's",
  [(EV, EV_CHECK, "if not WorkerManager.senderMayHire(connection, self.farmId) then")]),
 ("M11", "the NetworkSync route asks for the farm on the wire, not the sender's",
  [(BR, BR_CHECK, "if not WorkerManager.senderMayHire(connection, wireFarmId) then")]),
 ("M12", "the NetworkSync route looks the connection up with the farm id, not the user id",
  [(BR, BR_LOOKUP, "local connection = WorkerManager.connectionOfUser(farmId)")]),
 ("M13", "the NetworkSync route lets a user whose connection does not resolve through",
  [(BR, BR_CHECK, "if connection ~= nil and not WorkerManager.senderMayHire(connection, farmId) then")]),
 ("M14", "the own-event route asks with no connection",
  [(EV, EV_CHECK, "if not WorkerManager.senderMayHire(nil, senderFarm) then")]),
 ("M15", "the Esc page shows Fire to a player without the right",
  [(PDA, ON_FIRE, ON_FIRE.replace("mayHire and ", ""))]),
 ("M16", "the Esc page shows Hire to a player without the right",
  [(PDA, ON_HIRE, ON_HIRE.replace("mayHire and ", ""))]),
 ("M17", "a click on Hire from a player without the right is sent",
  [(PDA, H_GUARD, "or r == nil then")]),
 ("M18", "a click on Fire from a player without the right is sent",
  [(PDA, F_GUARD, "or w == nil or w.uuid == nil then")]),
 ("M19", "the Esc page's answer is inverted",
  [(PDA, LOCAL_MAY, "    return WorkerManager.localPlayerMayHire() == false")]),
 ("M20", "the client asks for no right at all",
  [(WM, CLIENT_ASK, "pcall(m.getHasPlayerPermission, m)")]),
 ("M21", "no engine call hides the buttons",
  [(WM, NO_ENGINE_CLIENT, NO_ENGINE_CLIENT.replace("return true end", "return false end"))]),
 ("M22", "an engine call that raises hides the buttons",
  [(WM, CLIENT_RAISE, CLIENT_RAISE.replace("return true end", "return false end"))]),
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
    for p in FILES:
        if os.path.exists(p + ".bak"):
            print("stale .bak next to", os.path.basename(p), ", restore by hand"); return 2
    base = {p: sha(p) for p in FILES}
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
    print("%d killed, %d survived, of %d" % (killed, survived, killed + survived))
    return 0 if survived == 0 else 1

sys.exit(main())
