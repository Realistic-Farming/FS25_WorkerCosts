#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""WC-T4: night and rain premiums follow the hours worked: does the bar catch the wrong fixes?

11 mutants, each a plausible wrong version, and each must send WC-T4-premium_at_work_time_test.lua RED:

  M1  settlement ignores the accrued factor (reads the present moment)            D2 R1 K1 S1
  M2  frame factor fixed at 1 (premium never accrues)                             N1 N2 N3 R1 R2
  M3  premium hours not reset after a settlement                                  M1 N4
  M4  rain dropped from the present factor                                        R1 R2
  M5  accrued factor divides by the wrong total (premium only)                    N2 N3 R1
  M6  dismissed row keeps its premium entry                                       K2
  M8  per-hectare factor weighted by hours, not area                              H2
  M9  a missing premium value bills at factor 0                                   H3
  M10  the next day's factor carries the previous day's weight                    N4
  M11  the per-hectare estimate reads the present moment for area already worked  E4
  M7  a work-time factor is ignored and the present moment is read                E3 D2

Each mutant undoes one piece of the per-frame premium accrual or the settlement's use of
it. The clamp to [1, NIGHT x WEATHER] has no mutant: no path produces a weighted value
outside the range; it guards a corrupt or foreign value.

Selection: run-tests.mjs (the whole suite). A stale .bak next to a source means an earlier run was
killed mid-mutant; the script refuses to start until it is restored by hand.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256.
A mutation that fails to apply aborts rather than reporting a survivor. A bar that
crashes (a Lua error) counts as red, and its line is printed.

Run from tools/test:  python3 mutate_wc_t4_premium_at_work_time.py   (--list prints the ids; --only M1,M3 runs some)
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
BAR = 'WC-T4-premium_at_work_time_test.lua'
SELECT = []
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
FILES = {
    "WS": os.path.join(ROOT, *['src', 'WorkerSystem.lua']),
    "WP": os.path.join(ROOT, *['src', 'WorkerWagePremiums.lua']),
}

# (id, what it does, file key, [(needle, replacement, exact count), ...])
MUTATIONS = [
    ('M1', 'settlement ignores the accrued factor (reads the present moment)', 'WS',
     [('self:_accruedWorkTimeFactor(vehicleId, hoursWorked, hectaresWorked))\n', 'nil)\n', 2)]),
    ('M2', 'frame factor fixed at 1 (premium never accrues)', 'WS',
     [('        frameFactor = self:_presentWorkTimeFactor()\n', '        frameFactor = 1.0\n', 1)]),
    ('M3', 'premium hours not reset after a settlement', 'WS',
     [('clean\n            self.workerHours[vehicleId] = 0\n            self.workerPremiumHours[vehicleId] = 0\n', 'clean\n            self.workerHours[vehicleId] = 0\n', 1)]),
    ('M4', 'rain dropped from the present factor', 'WP',
     [('        factor = factor * WorkerSystem.WEATHER_MULT\n', '', 1)]),
    ('M5', 'accrued factor divides by the wrong total (premium only)', 'WP',
     [('    return math.max(1.0, math.min(maxFactor, weighted / base))\n', '    return weighted > base and WorkerSystem.NIGHT_MULT or 1.0\n', 1)]),
    ('M6', 'dismissed row keeps its premium entry', 'WS',
     [('            self.workerPremiumHours[vehicleId] = nil\n', '', 1)]),
    ('M8', 'per-hectare factor weighted by hours, not area', 'WP',
     [('        weighted, base = self.workerPremiumHectares[vehicleId], hectaresWorked\n', '', 1)]),
    ('M9', 'a missing premium value bills at factor 0', 'WP',
     [('    if weighted == nil or base == nil or base <= 0 then\n        return 1.0\n', '    if base == nil or base <= 0 then\n        return 1.0\n    end\n    if weighted == nil then\n        return 0\n', 1)]),
    ('M10', "the next day's factor carries the previous day's weight", 'WS',
     [('clean\n            self.workerHours[vehicleId] = 0\n            self.workerPremiumHours[vehicleId] = 0\n', 'clean\n            self.workerHours[vehicleId] = 0\n            self.workerPremiumHours[vehicleId] = (self.workerPremiumHours[vehicleId] or 0) * 0.5\n', 1)]),
    ('M11', 'the per-hectare estimate reads the present moment for area already worked', 'WS',
     [('                self:_accruedWorkTimeFactor(vehicleId, 0, hectares))\n', '                nil)\n', 1)]),
    ('M7', 'a work-time factor is ignored and the present moment is read', 'WS',
     [('    if workTimeFactor ~= nil then\n', '    if false then\n', 1)]),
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
