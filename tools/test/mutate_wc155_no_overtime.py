#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""overtime is removed (WC-155, R-155): does the suite catch the wrong versions?

Each mutant is a plausible wrong version of the removal, and each must turn the suite
red. The line after each id says which files went red; WC-155-no_overtime_test.lua is
the new bar, the others are the bars the change touched.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256.
A mutation that fails to apply aborts rather than reporting a survivor. A bar that
crashes (a Lua error) counts as red.

Run from tools/test:  python3 mutate_wc155_no_overtime.py   (--list prints the ids; --only M1,M3 runs some)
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
    "UW": os.path.join(ROOT, 'src', 'WorkerUnsettledWages.lua'),
}


# (id, what it does, file key, [(needle, replacement, exact count), ...])
GH_UPDATE = ("    self:consumeInGameMs()   -- no wage reads it now (overtime is gone); kept for the RSF-F282 rewind guard and its log line\n",
             "    self._gh = (self._gh or 0) + self:consumeInGameMs() / WorkerSystem.DAY_MS * WorkerSystem.BILLED_HOURS_PER_DAY\n", 1)
GH_CALC = ("    -- 5. ProStaffCoOp wage modifier",
           "    if (self._gh or 0) > 8 then cost = cost * (1 + (1 - 8 / self._gh) * 0.5) end\n    -- 5. ProStaffCoOp wage modifier", 1)
STEP = ("    -- 5. ProStaffCoOp wage modifier", "    if hoursWorked > 8 then cost = cost * 1.5 end\n    -- 5. ProStaffCoOp wage modifier", 1)
MUTATIONS = [
    ('M1', 'the old game-clock counter back: the part above 8 counted hours x1.5', 'WS', [GH_UPDATE, GH_CALC]),
    ('M2', 'overtime moved to the operating hours: x1.5 step past 8 hours', 'WS', [STEP]),
    ('M3', 'overtime moved to the operating hours, graduated', 'WS',
     [("    -- 5. ProStaffCoOp wage modifier", "    if hoursWorked > 8 then cost = cost * (1 + (1 - 8 / hoursWorked) * 0.5) end\n    -- 5. ProStaffCoOp wage modifier", 1)]),
    ('M4', 'a cap instead of a premium: hours past 8 not billed', 'WS',
     [("    local cost = baseRate * hoursWorked\n", "    local cost = baseRate * math.min(hoursWorked, 8)\n", 1)]),
    ('M5', 'the level discount dropped with the overtime', 'WS',
     [("    cost = cost * (WorkerSystem.LEVEL_WAGE_FACTOR[level] or 1.0)\n", "", 1)]),
    ('M6', 'the fatigue surcharge dropped with the overtime', 'WS',
     [("        cost = cost * (1 + fatigue * WorkerSystem.FATIGUE_SURCHARGE)\n", "", 1)]),
    ('M7', 'the night and rain premium dropped with the overtime', 'WS',
     [("        cost = cost * workTimeFactor\n", "", 1), ("        cost = cost * self:_presentWorkTimeFactor()\n", "", 1)]),
    ('M8', 'the ProStaffCoOp factor dropped with the overtime', 'WS',
     [("    cost = cost * self:_proStaffWageModifier(billingFarm)\n", "", 1)]),
    ('M9', 'the estimate keeps an overtime step past 8 hours', 'WS',
     [("        total = total + self:calculateLaborCost(w, intervalHours, 0, rosterWorker)\n",
       "        total = total + self:calculateLaborCost(w, intervalHours, 0, rosterWorker) * (intervalHours > 8 and 1.5 or 1)\n", 1)]),
    ('M10', 'the save still writes the overtime counter', 'UW',
     [('            xmlFile:setFloat(rkey .. "#hours", hours or 0)\n', '            xmlFile:setFloat(rkey .. "#hours", hours or 0)\n            xmlFile:setFloat(rkey .. "#dailyHours", 0.0625)\n', 1)]),
    ('M11', 'a row restored from the save pays a surcharge (an old counter still read)', 'WS',
     [('            local name = self.workerNames[vehicleId] or "Dismissed Worker"\n',
       '            if restored ~= nil then wage = math.floor(wage * 1.1) end\n            local name = self.workerNames[vehicleId] or "Dismissed Worker"\n', 1),
      ("            local wage = self:calculateLaborCost(pseudoWorker, hoursWorked, 0, rosterWorker,\n",
       "            local restored = self.workerRestored[vehicleId]\n            local wage = self:calculateLaborCost(pseudoWorker, hoursWorked, 0, rosterWorker,\n", 1)]),
    ('M12', 'the work-time factor argument lost when the daily counter slot went (a nil there)', 'WS',
     [("                local wage = self:calculateLaborCost(worker, hoursWorked, 0, rosterWorker,\n                    self:_accruedWorkTimeFactor(vehicleId, hoursWorked))",
       "                local wage = self:calculateLaborCost(worker, hoursWorked, 0, rosterWorker,\n                    nil)", 1)]),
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
            print("  %-48s KILLED (%d red; %s%s)" % (label, mf, ", ".join(mred), "" if "WC-155-no_overtime_test.lua" in mred else "; NEW BAR NOT RED"))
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
