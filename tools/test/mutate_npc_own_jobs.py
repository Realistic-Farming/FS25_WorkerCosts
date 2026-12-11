#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""NPC own jobs not billed: does the bar catch the wrong fixes?

Each mutant is a plausible wrong version of WorkerSystem._isNpcFreeJob or of its call in
getActiveWorkers, and each must send WC-NPC-own_jobs_not_billed_test.lua RED:

  M1   the call in getActiveWorkers is removed (the revert)
  M2   the exemption never matches (always false)
  M3   the exemption matches every job (always true)
  M4   the getter is read through the class chain (no rawget): a class priced at 0 is free
  M5   a price of exactly 0 is not free (< 0 instead of <= 0)
  M6   any price at or below 1 is free (a priced getter is free)
  M7   a failing getter reads as free (pcall result ignored)
  M8   a getter that returns no number reads as free
  M9   only farm 1 is exempt (the test of the farm replaces the shape)
  M10  the exemption is read for the first job only (the loop stops at the first NPC job)
  M11  a non-table job is not guarded (rawget on a string)
  M12  the getter is called without the job (pcall(own))
  M13  NaN reads as free (the number check is dropped and NaN <= 0 is replaced)

Selection: run-tests.mjs (the whole suite). A stale .bak means an earlier run was killed;
the script refuses to start until it is restored by hand. Every edit asserts it LANDED by
exact occurrence count. Restore is proved by sha256. A bar that crashes counts as red.

Run from tools/test:  python3 mutate_npc_own_jobs.py   (--only M1,M3 runs some)
"""
import hashlib, os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
SRC = os.path.join(ROOT, "src", "WorkerSystem.lua")
BAR = "WC-NPC-own_jobs_not_billed_test.lua"
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")

CALL = "            elseif WorkerSystem._isNpcFreeJob(job) then\n                skip = true\n"
MUTANTS = {
    "M1": [(CALL, "")],
    "M2": [("    return ok and type(price) == \"number\" and price <= 0\n", "    return false\n")],
    "M3": [("    return ok and type(price) == \"number\" and price <= 0\n", "    return true\n")],
    "M4": [("    local own = rawget(job, \"getPricePerMs\")\n", "    local own = job.getPricePerMs\n")],
    "M5": [("type(price) == \"number\" and price <= 0", "type(price) == \"number\" and price < 0")],
    "M6": [("type(price) == \"number\" and price <= 0", "type(price) == \"number\" and price <= 1")],
    "M7": [("    return ok and type(price) == \"number\" and price <= 0\n", "    return (not ok) or (type(price) == \"number\" and price <= 0)\n")],
    "M8": [("    return ok and type(price) == \"number\" and price <= 0\n", "    return ok and (type(price) ~= \"number\" or price <= 0)\n")],
    "M9": [("    local own = rawget(job, \"getPricePerMs\")\n    if type(own) ~= \"function\" then\n        return false\n    end\n    local ok, price = pcall(own, job)\n    return ok and type(price) == \"number\" and price <= 0\n",
            "    return job.startedFarmId == 1 and rawget(job, \"getPricePerMs\") ~= nil\n")],
    "M10": [("            elseif WorkerSystem._isNpcFreeJob(job) then\n                skip = true\n", "            elseif WorkerSystem._isNpcFreeJob(job) then\n                break\n")],
    "M11": [("    if type(job) ~= \"table\" then\n        return false\n    end\n    local own = rawget", "    local own = rawget")],
    "M12": [("pcall(own, job)", "pcall(own)")],
    "M13": [("type(price) == \"number\" and price <= 0", "type(price) == \"number\" and not (price > 0)")],
}

def sha(p):
    return hashlib.sha256(open(p, "rb").read()).hexdigest()

def run_suite():
    r = subprocess.run(["node", "run-tests.mjs"], cwd=HERE, capture_output=True, text=True)
    out = r.stdout + r.stderr
    m = BAR_RE.search(out)
    red = (m is None) or int(m.group(3)) > 0 or "✗ " + BAR in out
    return red, out

def main():
    only = None
    if "--only" in sys.argv:
        only = sys.argv[sys.argv.index("--only") + 1].split(",")
    if os.path.exists(SRC + ".bak"):
        sys.exit("stale .bak: restore by hand")
    base = sha(SRC)
    red0, _ = run_suite()
    if red0:
        sys.exit("the bar is not green on the unmutated source")
    killed = 0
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
            red, _ = run_suite()
        finally:
            shutil.move(SRC + ".bak", SRC)
        assert sha(SRC) == base, "restore failed"
        print("%-4s %s" % (mid, "KILLED" if red else "SURVIVED"))
        killed += 1 if red else 0
    print("%d/%d killed" % (killed, len(ids)))
    sys.exit(0 if killed == len(ids) else 1)

main()
