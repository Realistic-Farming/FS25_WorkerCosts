#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""WC-T9: the day's unsettled wages survive a save and load: does the bar catch the wrong fixes?

11 mutants, each a plausible wrong version, and each must send WC-T9-save_unsettled_wages_test.lua RED:

  M1  the save writes no row (the old behaviour)                                          A3 A4 A6 C1 D1
  M2  no file is written when nothing is owed (a stale file survives)                     B1 B2
  M3  the restored overtime counter is not passed to the bill                             E1
  M4  a restored row shows a 'Job Complete' notice                                        F1
  M5  the merged-farm map is ignored                                                      H1
  M6  the load asks getFarmById (nil while the save loads in game) and drops the row      H2
  M7  the premium value is not restored                                                   I1
  M8  a second load in a session restores again                                           J2
  M9  the restored row is not removed after its bill                                      A5
  M10  a mid-session saveWorkerData writes the monthly book again (the double-bill path)  K1
  M11  a row with no job farm is not saved                                                L1

M1 is the revert: a save that writes no row is the code before the fix (nothing survives
the load). The wiring in main.lua and WorkerManager.lua is proved in game.

Selection: run-tests.mjs (the whole suite). A stale .bak next to a source means an earlier run was
killed mid-mutant; the script refuses to start until it is restored by hand.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256.
A mutation that fails to apply aborts rather than reporting a survivor. A bar that
crashes (a Lua error) counts as red, and its line is printed.

Run from tools/test:  python3 mutate_wc_t9_save_unsettled_wages.py   (--list prints the ids; --only M1,M3 runs some)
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
BAR = 'WC-T9-save_unsettled_wages_test.lua'
SELECT = []
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
FILES = {
    "UW": os.path.join(ROOT, *['src', 'WorkerUnsettledWages.lua']),
    "WS": os.path.join(ROOT, *['src', 'WorkerSystem.lua']),
    "WM": os.path.join(ROOT, *['src', 'WorkerManager.lua']),
}

# (id, what it does, file key, [(needle, replacement, exact count), ...])
MUTATIONS = [
    ('M1', 'the save writes no row (the old behaviour)', 'UW',
     [('        if ((hours or 0) > 0 or hectares > 0) and ws:_isRealFarmId(farmId) then\n', '        if false then\n', 1)]),
    ('M2', 'no file is written when nothing is owed (a stale file survives)', 'UW',
     [('    xmlFile:setInt(root .. "#rows", n)\n    xmlFile:save()\n', '    xmlFile:setInt(root .. "#rows", n)\n    if n > 0 then xmlFile:save() end\n', 1)]),
    ('M3', 'the restored overtime counter is not passed to the bill', 'WS',
     [('            local dailyHours = self.workerDailyHours[vehicleId] or (restored and restored.dailyHours)\n', '            local dailyHours = self.workerDailyHours[vehicleId]\n', 1)]),
    ('M4', "a restored row shows a 'Job Complete' notice", 'WS',
     [('self.settings.showNotifications and restored == nil then\n', 'self.settings.showNotifications then\n', 1)]),
    ('M5', 'the merged-farm map is ignored', 'UW',
     [('            farmId = mergedFarms[farmId]\n', '', 1)]),
    ('M6', 'the load asks getFarmById (nil while the save loads in game) and drops the row', 'UW',
     [('        if (hours > 0 or hectares > 0) and not ws:_isRealFarmId(farmId) then\n', '        if (hours > 0 or hectares > 0) and not (ws:_isRealFarmId(farmId) and g_farmManager:getFarmById(farmId) ~= nil) then\n', 1)]),
    ('M7', 'the premium value is not restored', 'UW',
     [('                ws.workerPremiumHours[key] = ph\n', '', 1)]),
    ('M8', 'a second load in a session restores again', 'UW',
     [('    if ws == nil or dir == nil or ws._unsettledLoaded then\n', '    if ws == nil or dir == nil then\n', 1)]),
    ('M9', 'the restored row is not removed after its bill', 'WS',
     [('            self.workerHours[vehicleId]      = nil\n', '', 1)]),
    ('M10', 'a mid-session saveWorkerData writes the monthly book again (the double-bill path)', 'WM',
     [('    if self.hireHall then\n        self.hireHall:save(missionInfo)\n    end\nend\n', '    if self.hireHall then\n        self.hireHall:save(missionInfo)\n    end\n    if self.workerSystem then self.workerSystem:saveMonthlyState(missionInfo) end\nend\n', 1)]),
    ('M11', 'a row with no job farm is not saved', 'UW',
     [('        local farmId = ws:_resolveBillingFarmId(ws.workerFarmId and ws.workerFarmId[key])\n', '        local farmId = ws.workerFarmId and ws.workerFarmId[key]\n', 1)]),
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
    """(passed, failed, crashed, tail). A Lua error on the bar line is a crash."""
    proc = subprocess.run(["node", "run-tests.mjs"] + SELECT, cwd=HERE, capture_output=True, text=True)
    out = re.sub(r"\x1b\[[0-9;]*m", "", (proc.stdout or "") + (proc.stderr or ""))
    m = BAR_RE.search(out)
    if not m:
        return None, None, False, out.strip()[-600:]
    crashed = "error" in m.group(1).lower()
    return int(m.group(2)), int(m.group(3)), crashed, m.group(0)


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
    p, f, crashed, tail = run_bar()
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
            mp, mf, mcrash, mtail = run_bar()
        finally:
            shutil.copyfile(path + ".bak", path)
            os.remove(path + ".bak")
        if mf is None:
            print("  %-48s DID NOT RUN\n%s" % (label, mtail))
            survived.append(label)
        elif mcrash:
            killed += 1
            print("  %-48s KILLED (the bar crashed: %s)" % (label, mtail))
        elif mf > 0:
            killed += 1
            print("  %-48s KILLED (%d red)" % (label, mf))
        else:
            survived.append(label)
            print("  %-48s SURVIVED" % label)

    if any(digest(f) != base[f] for f in files):
        print("\nRESULT: restore FAILED, a file is not byte-identical.")
        return 1
    p2, f2, c2, _ = run_bar()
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
