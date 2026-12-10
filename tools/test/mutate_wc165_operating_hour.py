#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""WC-165 operating hour: does the bar catch the wrong versions of the clock?

Each mutant is a plausible wrong version of the change in WorkerSystem.lua. A mutant is KILLED
when the whole suite goes red; the script also says whether WC-165-operating_hour_test.lua
itself is red (the bar is the one that must catch the clock, so every mutant must also be
red in the bar, except the ones marked [suite] that the older bars own).

  M1   wages accrue the game-day hours again (the revert)
  M2   the premium-weighted hours accrue the game-day hours
  M3   the operating hour is a real minute
  M4   a mission clock that moved backwards bills the negative span
  M5   the first observation bills from time 0 (no baseline)
  M6   the non-number guard on the mission clock is gone
  M7   the daily overtime counter moves to operating hours (overtime is not decided)
  M8   the estimate keeps the old half hour
  M9   the estimate has no guard for a time scale of 0
  M10  the estimate multiplies by the time scale instead of dividing
  M11  a disabled span is not cut off (the baseline stays)
  M12  the clock is read only while a helper works (idle time bills at the next job start)
  M13  the span is multiplied by the time scale (game time again)
  M14  the estimate accepts a negative time scale
  M15  the clock reads the dt argument of the frame, not the mission clock

Run from tools/test:  python3 mutate_wc165_operating_hour.py   (--only M1,M3 runs some)
A stale .bak means an earlier run was killed; the script refuses to start. Every edit asserts
it LANDED by exact occurrence count. Restore is proved by sha256.
"""
import hashlib, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
SRC = os.path.join(ROOT, "src", "WorkerSystem.lua")
BAR = "WC-165-operating_hour_test.lua"
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")

ACC = "self.workerHours[vehicleId] = self.workerHours[vehicleId] + operatingHoursThisFrame"
MUTANTS = {
    "M1": [(ACC, "self.workerHours[vehicleId] = self.workerHours[vehicleId] + billedHoursThisFrame")],
    "M2": [("(self.workerPremiumHours[vehicleId] or 0) + operatingHoursThisFrame * frameFactor", "(self.workerPremiumHours[vehicleId] or 0) + billedHoursThisFrame * frameFactor")],
    "M3": [("WorkerSystem.MS_PER_OPERATING_HOUR = 60 * 60 * 1000", "WorkerSystem.MS_PER_OPERATING_HOUR = 60 * 1000")],
    "M4": [("    if last == nil or now < last then\n        return 0\n    end\n    return now - last", "    if last == nil then\n        return 0\n    end\n    return now - last")],
    "M5": [("    if last == nil or now < last then\n        return 0\n    end\n    return now - last", "    if last == nil then\n        return now\n    end\n    if now < last then\n        return 0\n    end\n    return now - last")],
    "M6": [("    if type(now) ~= \"number\" or now ~= now then\n        return 0\n    end\n    local last", "    local last")],
    "M7": [("self.workerDailyHours[vehicleId] = (self.workerDailyHours[vehicleId] or 0) + billedHoursThisFrame", "self.workerDailyHours[vehicleId] = (self.workerDailyHours[vehicleId] or 0) + operatingHoursThisFrame")],
    "M8": [("    local intervalHours = self:getOperatingHoursPerGameDay()\n", "    local intervalHours = WorkerSystem.BILLED_HOURS_PER_DAY\n")],
    "M9": [("scale == scale and scale > 0 then", "scale == scale then")],
    "M10": [("        return 24 / scale\n", "        return 24 * scale\n")],
    "M11": [("        self.lastMissionTimeMs = nil   -- a disabled span is not operating time\n", "")],
    "M12": [("local operatingHoursThisFrame = self:consumeOperatingMs() / WorkerSystem.MS_PER_OPERATING_HOUR", "local operatingHoursThisFrame = ((#activeWorkers > 0) and self:consumeOperatingMs() or 0) / WorkerSystem.MS_PER_OPERATING_HOUR")],
    "M13": [("    return now - last\nend", "    return (now - last) * (g_currentMission:getEffectiveTimeScale() or 1)\nend")],
    "M14": [("scale == scale and scale > 0 then", "scale == scale and scale ~= 0 then")],
    "M15": [("local operatingHoursThisFrame = self:consumeOperatingMs() / WorkerSystem.MS_PER_OPERATING_HOUR", "local operatingHoursThisFrame = dt / WorkerSystem.MS_PER_OPERATING_HOUR")],
}

def sha(p):
    return hashlib.sha256(open(p, "rb").read()).hexdigest()

def run_suite():
    r = subprocess.run(["node", "run-tests.mjs"], cwd=HERE, capture_output=True, text=True)
    out = r.stdout + r.stderr
    m = BAR_RE.search(out)
    bar_red = (m is None) or int(m.group(3)) > 0 or "✗ " + BAR in out
    suite_red = r.returncode != 0
    return suite_red, bar_red

def main():
    only = None
    if "--only" in sys.argv:
        only = sys.argv[sys.argv.index("--only") + 1].split(",")
    if os.path.exists(SRC + ".bak"):
        sys.exit("stale .bak: restore by hand")
    base = sha(SRC)
    s0, b0 = run_suite()
    if s0 or b0:
        sys.exit("the suite is not green on the unmutated source")
    killed = bar_killed = 0
    ids = [k for k in MUTANTS if only is None or k in only]
    for mid in ids:
        text = open(SRC, encoding="utf-8").read()
        new = text
        for old, rep in MUTANTS[mid]:
            n = new.count(old)
            if n != 1:
                sys.exit("%s: anchor applied %d times" % (mid, n))
            new = new.replace(old, rep)
        shutil.copy(SRC, SRC + ".bak")
        try:
            open(SRC, "w", encoding="utf-8").write(new)
            suite_red, bar_red = run_suite()
        finally:
            shutil.move(SRC + ".bak", SRC)
        assert sha(SRC) == base, "restore failed"
        print("%-4s %s%s" % (mid, "KILLED" if suite_red else "SURVIVED", "" if bar_red else "  (bar green: older bars killed it)"))
        killed += 1 if suite_red else 0
        bar_killed += 1 if bar_red else 0
    print("%d/%d killed by the suite, %d/%d by the new bar" % (killed, len(ids), bar_killed, len(ids)))
    sys.exit(0 if killed == len(ids) else 1)

main()
