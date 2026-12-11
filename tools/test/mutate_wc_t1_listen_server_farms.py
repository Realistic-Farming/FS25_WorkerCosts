#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""a listen server bills every farm's helpers: does the bar catch the wrong fixes?

30 mutants, each a plausible wrong version, and each must send WC-T1-listen_server_farms_test.lua RED:

  M1  billing keeps the local-farm filter (the old code)           farm 2 is never billed
  M2  update accrues with the screen list                          farm 2 accrues no hours
  M3  the settlement uses the screen list                          an active farm-2 helper is settled as dismissed
  M4  single player bills every farm too                           single player bills an NPC neighbour's job (#32)
  M5  every farm is shown                                          the host sees farm 2's notices and Month figure
  M6  the Worker Payment notice has no farm gate                   the host sees farm 2's charge
  M7  the Job Complete notice has no farm gate                     the host sees farm 2's job end
  M8  the Month figure counts every farm                           the host's Month includes farm 2
  M9  no automatic payment of other farms' parts                   the host's dialog decides farm 2
  M10  the host's own part is also paid without a dialog           the host cannot decide its part
  M11  a dedicated server counts as a listen host                  an older save's 20% is lost on a dedicated server
  M12  the dialog lists paid parts                                 the host's dialog shows farm 2's rows
  M13  the 20% goes to every part (the old rule)                   farm 2 pays for the host's Decline
  M14  the Decline does not record its farm                        a farm change moves the 20%
  M15  the save does not write the declining farm                  the farm is lost on a load
  M16  the load ignores the declining farm                         the farm is lost on a load
  M17  the dialog prices with the bill's flag only                 the dialog shows a 20% that is not charged
  M18  an older save's flag also hits parts paid without a dialog  farm 2 pays the host's old 20%
  M19  the mode-switch notice gives every farm's money             the host sees farm 2's money
  M20  a fully paid bill is kept                                   a resolved bill stays in the book
  M21  single player cannot owe (a Decline is not a debt there)   single player goes back to the next-bill 20%
  M22  a listen host bills a farm that does not exist              money aimed at an NPC mod's farm id
  M23  the Decline records the host's current farm                 a farm change before Decline moves the 20%
  M24  the declining farm is not cleared by the bill               a stale farm is saved for later months
  M25  the part's 20% flag is not saved                            a reloaded quote adds a 20% that is not charged
  M26  the Month figure counts every farm's unpaid parts           the host's Month includes another farm's part
  M27  a client counts as a billing server                         a client would bill every farm
  M28  a farm merge leaves the declining farm behind               the 20% points at a farm that is gone
  M29  a listen host cannot owe (its Decline is not a debt)       the host's Decline goes back to the next-bill 20%
  M30  a debt Decline also sets the next-bill 20% flag             the host pays the late charge twice

M1 is the behaviour before the fix (the billing list keeps the local-farm filter). M2 to
M30 each remove or bend one part of the fix.

Selection: run-tests.mjs (the whole suite). A stale .bak next to a source means an earlier run was
killed mid-mutant; the script refuses to start until it is restored by hand.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256.
A mutation that fails to apply aborts rather than reporting a survivor. A bar that
crashes (a Lua error) counts as red, and its line is printed.

Run from tools/test:  python3 mutate_wc_t1_listen_server_farms.py   (--list prints the ids; --only M1,M3 runs some)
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
BAR = 'WC-T1-listen_server_farms_test.lua'
SELECT = []
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
FILES = {
    "WS": os.path.join(ROOT, *['src', 'WorkerSystem.lua']),
    "LH": os.path.join(ROOT, *['src', 'WorkerListenHost.lua']),
    "WD": os.path.join(ROOT, *['src', 'WorkerWageDebt.lua']),
}

# (id, what it does, file key, [(needle, replacement, exact count), ...])
MUTATIONS = [
    ('M1', 'billing keeps the local-farm filter (the old code)', 'WS',
     [('    if not (forBilling and self:_billsEveryFarm()) then\n', '    if true then\n', 1)]),
    ('M2', 'update accrues with the screen list', 'WS',
     [("    local activeWorkers = self:getActiveWorkers(true)   -- every farm's helpers on a multiplayer server (WC-T1)\n", '    local activeWorkers = self:getActiveWorkers()\n', 1)]),
    ('M3', 'the settlement uses the screen list', 'WS',
     [('    local activeWorkers = self:getActiveWorkers(true)   -- the same helpers that update accrued (WC-T1)\n', '    local activeWorkers = self:getActiveWorkers()\n', 1)]),
    ('M4', 'single player bills every farm too', 'LH',
     [('    return mission ~= nil and mission.missionDynamicInfo ~= nil\n        and mission.missionDynamicInfo.isMultiplayer == true\n', '    return mission ~= nil\n', 1)]),
    ('M5', 'every farm is shown', 'LH',
     [('    local mine = self:_localRealFarmId()\n    return mine == nil or farmId == mine\n', '    return true\n', 1)]),
    ('M6', 'the Worker Payment notice has no farm gate', 'WS',
     [('    if not silent and self.settings.showNotifications and self:_isShownFarm(farmId) then\n', '    if not silent and self.settings.showNotifications then\n', 1)]),
    ('M7', 'the Job Complete notice has no farm gate', 'WS',
     [('restored == nil and self:_isShownFarm(farmId) then\n', 'restored == nil then\n', 1)]),
    ('M8', 'the Month figure counts every farm', 'WS',
     [('        if self:_isShownFarm(farmId) then\n            total = total + sum\n', '        if true then\n            total = total + sum\n', 1)]),
    ('M9', "no automatic payment of other farms' parts", 'WS',
     [('    if self:_isListenHost() and self:_payPartsWithoutDialog(bill) then\n', '    if false then\n', 1)]),
    ('M10', "the host's own part is also paid without a dialog", 'LH',
     [('    return farmId ~= self:_localRealFarmId()\n', '    return true\n', 1)]),
    ('M11', 'a dedicated server counts as a listen host', 'LH',
     [('    return self:_billsEveryFarm() and g_client ~= nil\n', '    return self:_billsEveryFarm()\n', 1)]),
    ('M12', 'the dialog lists paid parts', 'WS',
     [('        for _, row in ipairs(part.status == WorkerSystem.PART_UNPAID and part.baseRows or {}) do\n', '        for _, row in ipairs(part.baseRows or {}) do\n', 1)]),
    ('M13', 'the 20% goes to every part (the old rule)', 'WS',
     [('        local partPenalty = penalty and self:_declinePenaltyApplies(farmId)\n', '        local partPenalty = penalty\n', 1)]),
    ('M14', 'the Decline does not record its farm', 'WS',
     [('    self.declinedFarmId = declinedFarm\n', '    self.declinedFarmId = nil\n', 1)]),
    ('M15', 'the save does not write the declining farm', 'WS',
     [('    xmlFile:setInt(root .. "#declinedFarmId", self.declinedFarmId or -1)  -- WC-T1; -1: none\n', '', 1)]),
    ('M16', 'the load ignores the declining farm', 'WS',
     [('    self.declinedFarmId     = self:_isRealFarmId(declinedFarmId) and declinedFarmId or nil\n', '    self.declinedFarmId     = nil\n', 1)]),
    ('M17', "the dialog prices with the bill's flag only", 'WS',
     [('        local penalty = part.penaltyApplied\n        if penalty == nil then penalty = bill.penaltyApplied == true end\n', '        local penalty = bill.penaltyApplied == true\n', 1)]),
    ('M18', "an older save's flag also hits parts paid without a dialog", 'LH',
     [('    return not self:_isPaidWithoutDialog(farmId)\nend\n', '    return true\nend\n', 1)]),
    ('M19', "the mode-switch notice gives every farm's money", 'WS',
     [('        if self.settings.showNotifications and shown > 0 then\n            local money = g_i18n and g_i18n:formatMoney(shown, 0, true, true) or tostring(shown)\n', '        if self.settings.showNotifications then\n            local money = g_i18n and g_i18n:formatMoney(paidTotal, 0, true, true) or tostring(paidTotal)\n', 1)]),
    ('M20', 'a fully paid bill is kept', 'LH',
     [('    if self:_billFullyResolved(bill) then\n        self.salaryBills[bill.id] = nil\n    end\n    return not left\n', '    return not left\n', 1)]),
    ('M21', 'single player cannot owe (a Decline is not a debt there)', 'WD',
     [('    return farmId ~= nil and farmId == self:_debtFarmId()\nend', '    return farmId ~= nil and farmId == self:_debtFarmId() and self:_billsEveryFarm()\nend', 1)]),
    ('M22', 'a listen host bills a farm that does not exist', 'WS',
     [('            elseif forBilling and not self:_listenHostBillsFarm(jobFarmId) then\n', '            elseif false then\n', 1)]),
    ('M23', "the Decline records the host's current farm", 'WS',
     [('    self.declinedFarmId = declinedFarm\n', '    self.declinedFarmId = self:_localRealFarmId()\n', 1)]),
    ('M24', 'the declining farm is not cleared by the bill', 'WS',
     [('    self.declinedLastMonth = false\n    self.declinedFarmId = nil\n    return bill\n', '    self.declinedLastMonth = false\n    return bill\n', 1)]),
    ('M25', "the part's 20% flag is not saved", 'WS',
     [('                xmlFile:setBool(pkey .. "#penaltyApplied", part.penaltyApplied)  -- WC-T1\n', '', 1)]),
    ('M26', "the Month figure counts every farm's unpaid parts", 'WS',
     [('            if part.status == WorkerSystem.PART_UNPAID and (part.remaining or 0) > 0\n                and self:_isShownFarm(part.farmId) then\n', '            if part.status == WorkerSystem.PART_UNPAID and (part.remaining or 0) > 0 then\n', 1)]),
    ('M27', 'a client counts as a billing server', 'LH',
     [('        and mission.getIsServer ~= nil and mission:getIsServer() == true\n', '', 1)]),
    ('M28', 'a farm merge leaves the declining farm behind', 'WS',
     [('    if declinedTarget ~= nil and self:_isRealFarmId(declinedTarget) then\n', '    if false then\n', 1)]),
    ('M29', 'a listen host cannot owe (its Decline is not a debt)', 'WD',
     [('    return farmId ~= nil and farmId == self:_debtFarmId()\nend', '    return farmId ~= nil and farmId == self:_debtFarmId() and not self:_isListenHost()\nend', 1)]),
    ('M30', 'a debt Decline also sets the next-bill 20% flag', 'WS',
     [('    if returned then\n        self.declinedLastMonth = true\n', '    if returned or debtAdded > 0 then\n        self.declinedLastMonth = true\n', 1)]),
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
