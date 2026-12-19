#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""an AutoDrive driver bills its owner farm (WC-AD, R-155): does the suite catch the wrong versions?

Each mutant is a plausible wrong version of the AutoDrive billing, and each must turn the suite
red. The line after each id says which files went red; WC-AD-autodrive_billing_test.lua is
the new bar.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256.
A mutation that fails to apply aborts rather than reporting a survivor. A bar that
crashes (a Lua error) counts as red.

Run from tools/test:  python3 mutate_wc_ad_autodrive_billing.py   (--list prints the ids; --only M1,M3 runs some)
"""
import hashlib
import io
import os
import re
import shutil
import subprocess
import sys

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
SELECT = []
LINE_RE = re.compile(r"^\S*\s*(\S+_test\.lua)([^\n(]*)\((\d+) passed, (\d+) failed", re.M)
FILES = {
    "WS": os.path.join(ROOT, 'src', 'WorkerSystem.lua'),
}


# (id, what it does, file key, [(needle, replacement, exact count), ...])
# (id, what it does, file key, [(needle, replacement, exact count), ...])
CALL = "    self:_addAutoDriveWorkers(workers, jobVehicles, playerFarmId, forBilling)\n"
MUTATIONS = [
    ('M1', 'the AutoDrive rows are never added (the old behaviour)', 'WS', [(CALL, "", 1)]),
    ('M2', 'a vehicle with a running AI job also gets an AutoDrive row (double bill)', 'WS',
     [("        if vehicle.ad ~= nil and not jobVehicles[vehicle] and WorkerSystem._isAutoDriveDriver(vehicle) then\n",
       "        if vehicle.ad ~= nil and WorkerSystem._isAutoDriveDriver(vehicle) then\n", 1)]),
    ('M3', 'only billed jobs own their vehicle: an NPCFavor job leaves it to AutoDrive', 'WS',
     [("            if jobVehicle ~= nil then jobVehicles[jobVehicle] = true end\n",
       "            if jobVehicle ~= nil and not WorkerSystem._isNpcFreeJob(job) then jobVehicles[jobVehicle] = true end\n", 1)]),
    ('M4', 'a trailed harvester that shares the state is a second driver', 'WS',
     [("    if state.vehicle ~= vehicle then\n        return false   -- not the vehicle the state module names (or a version that does not say): never guess\n    end\n", "", 1)]),
    ('M5', 'a spectator, invalid or missing farm is billed', 'WS',
     [("            if self:_isRealFarmId(farmId)\n                and not (self:_isRealFarmId(playerFarmId)", "            if true\n                and not (self:_isRealFarmId(playerFarmId)", 1)]),
    ('M6', 'another farm\'s driver is billed to the player\'s farm on a machine with a farm', 'WS',
     [("                and not (self:_isRealFarmId(playerFarmId) and farmId ~= playerFarmId)\n", "", 1)]),
    ('M7', 'a listen host bills the driver of a farm that does not exist', 'WS',
     [("                and not (forBilling and not self:_listenHostBillsFarm(farmId)) then\n", "                then\n", 1)]),
    ('M8', 'any truthy answer counts as active', 'WS',
     [("    return ok and active == true\n", "    return ok and active\n", 1)]),
    ('M9', 'no protection against an error from the other mod', 'WS',
     [("    local ok, active = pcall(state.isActive, state)\n", "    local ok, active = true, state.isActive(state)\n", 1)]),
    ('M10', 'getOwnerFarmId called without checking it exists', 'WS',
     [("            if vehicle.getOwnerFarmId then\n                local ok, id = pcall(vehicle.getOwnerFarmId, vehicle)\n                if ok then farmId = id end\n            end\n",
       "            farmId = vehicle:getOwnerFarmId()\n", 1)]),
    ('M11', 'the driver is listed only for billing, not for the screens and the estimate', 'WS',
     [(CALL, "    if forBilling then self:_addAutoDriveWorkers(workers, jobVehicles, playerFarmId, forBilling) end\n", 1)]),
    ('M12', 'the row carries the AutoDrive state as a job (the skill factor reads it)', 'WS',
     [("                    job         = nil,\n", "                    job         = { getSkillLevel = function() return 1 end },\n", 1)]),
    ('M13', 'the driver bills the local player\'s farm instead of the owner farm', 'WS',
     [("            if self:_isRealFarmId(farmId)\n", "            if g_currentMission:getFarmId() ~= nil then farmId = g_currentMission:getFarmId() end\n            if self:_isRealFarmId(farmId)\n", 1)]),
    ('M15', 'the roster is read for a driver: a bound worker\'s level and name apply', 'WS',
     [("        if self.roster and not worker.autoDrive then\n", "        if self.roster then\n", 1)]),
    ('M16', 'the estimate prices a driver as the bound roster worker', 'WS',
     [("        local rosterWorker = not w.autoDrive and self.roster", "        local rosterWorker = self.roster", 1)]),
    ('M17', 'a state module that does not name its vehicle counts', 'WS',
     [("    if state.vehicle ~= vehicle then\n", "    if state.vehicle ~= nil and state.vehicle ~= vehicle then\n", 1)]),
    ('M18', 'no AI system: the scan is skipped (the old early return)', 'WS',
     [("    local activeJobs = aiSystem and aiSystem.getActiveJobs and aiSystem:getActiveJobs() or {}\n",
       "    if not aiSystem or not aiSystem.getActiveJobs then return workers end\n    local activeJobs = aiSystem:getActiveJobs()\n    if not activeJobs then return workers end\n", 1)]),
    ('M14', 'isActive called as a plain function, not a method', 'WS',
     [("    local ok, active = pcall(state.isActive, state)\n", "    local ok, active = pcall(state.isActive)\n", 1)]),
]

def read(path):
    with io.open(path, "r", encoding="utf-8", newline="") as fh:
        return fh.read()


def write(path, s):
    with io.open(path, "w", encoding="utf-8", newline="") as fh:
        fh.write(s)


def digest(path):
    return hashlib.sha256(read(path).encode("utf-8")).hexdigest()[:12]


def run_bar():
    """(passed, failed, crashed, tail, red files). The whole suite; a Lua error in a file is a crash."""
    proc = subprocess.run(["node", "run-tests.mjs"] + SELECT, cwd=HERE, capture_output=True, text=True)
    out = re.sub(r"\x1b\[[0-9;]*m", "", (proc.stdout or "") + (proc.stderr or ""))
    m = re.search(r"(PASS|FAIL) - (\d+) assertions passed, (\d+) failed across (\d+) files", out)
    if not m:
        return None, None, False, out.strip()[-600:], []
    red = [mm.group(1) for mm in re.finditer(r"^\S+ (\S+_test\.lua)[^\n]*", out, re.M) if out[mm.start():mm.start() + 1] == "\u2717"]
    crashed = any("Lua error" in ln for ln in out.splitlines())
    return int(m.group(2)), int(m.group(3)), crashed, m.group(0), red


def apply(src, edits):
    for needle, repl, count in edits:
        n = src.count(needle)
        if n != count:
            crlf = needle.replace("\n", "\r\n")
            if src.count(crlf) != count:
                return None, "needle found %d time(s), expected %d: %r" % (n, count, needle[:60])
            needle, repl = crlf, repl.replace("\n", "\r\n")
        src = src.replace(needle, repl, count)
    return src, ""


def main(argv):
    if "--list" in argv:
        print(" ".join(m[0] for m in MUTATIONS))
        return 0
    only = None
    if "--only" in argv:
        only = set(argv[argv.index("--only") + 1].split(","))
        unknown = only - {m[0] for m in MUTATIONS}
        if unknown:
            print("ABORT: unknown mutant id(s): %s" % ", ".join(sorted(unknown)))
            return 1
    files = sorted(set(FILES.values()))
    stale = [f + ".bak" for f in files if os.path.exists(f + ".bak")]
    if stale:
        print("ABORT: a stale backup exists (an earlier run was killed mid-mutant): %s\n"
              "Restore the source from it (or from git) and delete it first." % ", ".join(stale))
        return 1
    base = {f: digest(f) for f in files}
    p, f, crashed, tail, _ = run_bar()
    if p is None or crashed or f != 0 or p == 0:
        print("ABORT: the bar is not green before mutating.\n" + tail)
        return 1
    print("baseline        : %d passed, %d failed\n" % (p, f))

    killed, survived, unapplied = 0, [], []
    for mid, name, key, edits in MUTATIONS:
        if only is not None and mid not in only:
            continue
        label = "%s %s" % (mid, name)
        path = FILES[key]
        base_src = read(path)
        mutated, why = apply(base_src, edits)
        if mutated is None or mutated == base_src:
            unapplied.append(label)
            print("  %-48s MUTATION DID NOT APPLY (%s)" % (label, why or "no change"))
            continue
        shutil.copyfile(path, path + ".bak")
        try:
            write(path, mutated)
            mp, mf, mcrash, mtail, mred = run_bar()
        finally:
            shutil.copyfile(path + ".bak", path)
            os.remove(path + ".bak")
        if mf is None:
            print("  %-48s DID NOT RUN\n%s" % (label, mtail))
            survived.append(label)
        elif mcrash:
            killed += 1
            print("  %-48s KILLED (crash; red: %s)" % (label, ", ".join(mred)))
        elif mf > 0:
            killed += 1
            print("  %-48s KILLED (%d red; %s%s)" % (label, mf, ", ".join(mred), "" if "WC-AD-autodrive_billing_test.lua" in mred else "; NEW BAR NOT RED"))
        else:
            survived.append(label)
            print("  %-48s SURVIVED" % label)

    if any(digest(f) != base[f] for f in files):
        print("\nRESULT: restore FAILED, a file is not byte-identical.")
        return 1
    p2, f2, c2, _, _ = run_bar()
    print("\nafter restore   : %d passed, %d failed (sources byte-identical)" % (p2, f2))
    if c2 or f2 != 0 or p2 != p:
        print("RESULT: the bar is not green again after restore.")
        return 1
    if unapplied or survived:
        print("RESULT: %d killed, %d SURVIVED, %d unapplied.%s%s" % (
            killed, len(survived), len(unapplied),
            (" Survived: " + "; ".join(survived) + ".") if survived else "",
            (" Not applied (a red result would be unattributable): " + "; ".join(unapplied) + ".") if unapplied else ""))
        return 1
    print("RESULT: %d killed, 0 survived, 0 unapplied." % killed)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
