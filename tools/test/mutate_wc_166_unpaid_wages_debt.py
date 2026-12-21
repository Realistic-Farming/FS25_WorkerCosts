#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""WC-166: unpaid wages become a debt that blocks new helpers: does the bar catch the wrong versions?

Each mutant is a plausible wrong version of the change, and each must send
WC-166-unpaid_wages_debt_test.lua RED (some row fails, or the bar crashes):

  M1  Decline adds no late charge                         A3
  M2  the late charge is not floored per worker row       A8
  M3  no grace (blocked on the due day)                   C3 (day 10 helper start refused)
  M4  a grace of 3 days                                   C7 (day 12 not blocked)
  M5  the block starts one day late                       C7
  M6  a later Decline moves the due day later             B4
  M7  Pay with too little money still charges             F1
  M8  Pay with too little money adds the late charge      F3
  M9  the conveyor job class is not guarded               C9
  M10 AISystem:startJob is not guarded                    C12
  M11 the refusal is not the engine's NO_PERMISSION       C9
  M12 a refused request shows no notice                   C10
  M13 a looping job still loops while blocked             D4
  M14 a hire is not refused                               E3
  M15 Pay of the debt charges without the funds           G9
  M16 Pay of the debt leaves the debt in place            G4
  M17 the debt is not saved                               H3
  M18 the load takes today as the due day                 H4
  M19 Monthly Salary off drops the debt                   I1
  M20 the calendar day (that wraps) is used               B6
  M21 Decline still marks the next bill for another 20%   A4
  M22 the AutoDrive guard also stops a running drive      J6
  M23 any farm's part can owe (a dedicated server too)    I7, I9
  M24 an old unpaid part is not adopted                   H12
  M25 the bill open in the dialog is adopted too          H17
  M26 the day-before warning repeats every tick           C5
  M27 the mod switched off still blocks                   I4
  M28 the payroll reader does not list the debt           K6
  M29 the dialog is not told the old debt                 K2
  M30 exactly enough money counts as too little           F7
  M31 every farm shares farm 1's debt                     C16
  M32 the block-day notice shows every tick               C8 (it must show once)
  M33 the AutoDrive guard is not installed                J3
  M34 the debt is due on the day of the click, not of the bill   B7
  M37 the request event is not guarded (Courseplay starts)  C20
  M38 AutoDrive is looked up as a plain global             J3
  M39 a debt this machine cannot pay still blocks          I17, I19
  M40 a skipped block day shows no notice                  C24
  M41 a damaged due day is read as day 0                   C27
  M42 the request-event refusal is not the engine state    C20b
  M43 AutoDrive is looked up in our own _G                 J3 (the engine env is only reached by getfenv)
  M35 a client can press the roster panel's Pay                    L8
  M36 the console command pays with nothing checked               L9

Selection: run-tests.mjs (the whole suite). A stale .bak next to a source means an earlier run was
killed mid-mutant; the script refuses to start until it is restored by hand.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256. A mutation that
fails to apply aborts rather than reporting a survivor. A bar that crashes counts as red.

Run from tools/test:  python3 mutate_wc_166_unpaid_wages_debt.py   (--list prints the ids; --only M1,M3 runs some)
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
BAR = 'WC-166-unpaid_wages_debt_test.lua'
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
FILES = {
    "DEBT": os.path.join(ROOT, "src", "WorkerWageDebt.lua"),
    "WS": os.path.join(ROOT, "src", "WorkerSystem.lua"),
    "WM": os.path.join(ROOT, "src", "WorkerManager.lua"),
    "PANEL": os.path.join(ROOT, "src", "gui", "WCRosterPanel.lua"),
    "GUI": os.path.join(ROOT, "src", "settings", "WorkerSettingsGUI.lua"),
}

# (id, what it does, file key, [(needle, replacement, exact count), ...])
MUTATIONS = [
    ('M1', 'Decline adds no late charge', 'DEBT',
     [('        sum = sum + math.floor(row.amount * 1.20)\n', '        sum = sum + row.amount\n', 1)]),
    ('M2', 'the late charge is not floored per worker row', 'DEBT',
     [('        sum = sum + math.floor(row.amount * 1.20)\n', '        sum = sum + row.amount * 1.20\n', 1),
      ('    amount = math.floor(tonumber(amount) or 0)\n', '    amount = tonumber(amount) or 0\n', 1)]),
    ('M3', 'no grace (blocked on the due day)', 'DEBT',
     [('WorkerWageDebt.GRACE_DAYS  = 2 ', 'WorkerWageDebt.GRACE_DAYS  = 0 ', 1)]),
    ('M4', 'a grace of 3 days', 'DEBT',
     [('WorkerWageDebt.GRACE_DAYS  = 2 ', 'WorkerWageDebt.GRACE_DAYS  = 3 ', 1)]),
    ('M5', 'the block starts one day late', 'DEBT',
     [('    return today ~= nil and today >= blockDay\n', '    return today ~= nil and today > blockDay\n', 1)]),
    ('M6', 'a later Decline moves the due day later', 'DEBT',
     [('        if dueDay < e.dueDay then e.dueDay = dueDay end\n    end\n    return true\n', '        if dueDay > e.dueDay then e.dueDay = dueDay end\n    end\n    return true\n', 1)]),
    ('M7', 'Pay with too little money still charges', 'DEBT',
     [('    if type(balance) ~= "number" or balance >= part.remaining then return false end\n', '    if true then return false end\n', 1)]),
    ('M8', 'Pay with too little money adds the late charge', 'DEBT',
     [('    if not self:addWageDebt(part.farmId, part.remaining, dueDay) then return false end\n', '    if not self:addWageDebt(part.farmId, math.floor(part.remaining * 1.2), dueDay) then return false end\n', 1)]),
    ('M9', 'the conveyor job class is not guarded', 'DEBT',
     [('    wrapStartable(AIJobConveyor)\n', '', 1)]),
    ('M10', 'AISystem:startJob is not guarded', 'DEBT',
     [('            if ws ~= nil and ws:isWageBlocked(startFarmId) then\n', '            if false then\n', 1)]),
    ('M11', "the refusal is not the engine's NO_PERMISSION", 'DEBT',
     [('            return false, class.START_ERROR_NO_PERMISSION\n', '            return false, class.START_ERROR_LIMIT_REACHED\n', 1)]),
    ('M12', 'a refused request shows no notice', 'DEBT',
     [('            ws:noticeWageBlock(farmId)\n            return false, class.START_ERROR_NO_PERMISSION\n', '            return false, class.START_ERROR_NO_PERMISSION\n', 1)]),
    ('M13', 'a looping job still loops while blocked', 'DEBT',
     [('    wrapLooping(AIJobDeliver)\n    wrapLooping(AIJobLoadAndDeliver)\n', '', 1)]),
    ('M14', 'a hire is not refused', 'WM',
     [('        if hireFarm ~= nil and ws:isWageBlocked(hireFarm) then\n', '        if false then\n', 1)]),
    ('M15', 'Pay of the debt charges without the funds', 'DEBT',
     [('    if type(balance) ~= "number" or balance < owed then\n', '    if false then\n', 1)]),
    ('M16', 'Pay of the debt leaves the debt in place', 'DEBT',
     [('    self:_wageDebtBook()[farmId] = nil\n    self:_wageDebtNotice("wc_debt_paid"', '    self:_wageDebtNotice("wc_debt_paid"', 1)]),
    ('M17', 'the debt is not saved', 'DEBT',
     [('        if (e.owed or 0) > 0 and self:_isRealFarmId(farmId) then\n            local key', '        if false then\n            local key', 1)]),
    ('M18', 'the load takes today as the due day', 'DEBT',
     [('        local dueDay = xmlFile:getInt(key .. "#dueDay", 0)\n', '        local dueDay = self:_calendarDay() or 0\n', 1)]),
    ('M19', 'Monthly Salary off drops the debt', 'DEBT',
     [('    self:_adoptUnpaidParts()\n    self:_installAutoDriveGuard()\n', '    if not self.settings.monthlySalaryEnabled then self.wageDebt = {} end\n    self:_adoptUnpaidParts()\n    self:_installAutoDriveGuard()\n', 1)]),
    ('M20', 'the calendar day (that wraps) is used', 'DEBT',
     [('    local day = env and (env.currentMonotonicDay or env.currentDay)\n', '    local day = env and env.currentDay\n', 1)]),
    ('M21', 'Decline still marks the next bill for another 20%', 'WS',
     [('    if returned then\n        self.declinedLastMonth = true\n    end\n', '    self.declinedLastMonth = true\n', 1)]),
    ('M22', 'the AutoDrive guard also stops a running drive', 'DEBT',
     [('        if ws ~= nil and sm ~= nil and sm.isActive ~= nil and not sm:isActive()\n', '        if ws ~= nil and sm ~= nil and sm.isActive ~= nil\n', 1)]),
    ('M23', 'any farm part can owe (a dedicated server too)', 'DEBT',
     [('    return farmId ~= nil and farmId == self:_debtFarmId()\n', '    return farmId ~= nil\n', 1)]),
    ('M24', 'an old unpaid part is not adopted', 'DEBT',
     [('    self:_adoptUnpaidParts()\n    self:_installAutoDriveGuard()\n', '    self:_installAutoDriveGuard()\n', 1)]),
    ('M25', 'the bill open in the dialog is adopted too', 'DEBT',
     [('        if billId ~= pendingId then\n', '        if true then\n', 1)]),
    ('M26', 'the day-before warning repeats every tick', 'DEBT',
     [('            if today == blockDay - 1 and e.warnedDay ~= today then\n', '            if today == blockDay - 1 then\n', 1)]),
    ('M27', 'the mod switched off still blocks', 'DEBT',
     [('    if self.settings == nil or self.settings.enabled ~= true then return false end\n', '', 1)]),
    ('M28', 'the payroll reader does not list the debt', 'WS',
     [('    if owedDebt ~= nil and withinHorizon(asOf.monotonicDay, asOf.timeOfDayMs) then\n', '    if false then\n', 1)]),
    ('M29', 'the dialog is not told the old debt', 'WS',
     [('        g_wcSalaryDialog:setDebtLine(self:getWageDebtLine())\n', '', 1)]),
    ('M30', 'exactly enough money counts as too little', 'DEBT',
     [('    if type(balance) ~= "number" or balance >= part.remaining then return false end\n', '    if type(balance) ~= "number" or balance > part.remaining then return false end\n', 1)]),
    ('M31', "every farm shares farm 1's debt", 'DEBT',
     [('    local e = farmId ~= nil and self:_wageDebtBook()[farmId] or nil\n', '    local e = farmId ~= nil and self:_wageDebtBook()[1] or nil\n', 1)]),
    ('M32', 'the block-day notice shows every tick', 'DEBT',
     [('            elseif today >= blockDay and e.blockedDay == nil then\n', '            elseif today >= blockDay then\n', 1)]),
    ('M33', 'the AutoDrive guard is not installed', 'DEBT',
     [('    self:_adoptUnpaidParts()\n    self:_installAutoDriveGuard()\n', '    self:_adoptUnpaidParts()\n', 1)]),
    ('M34', 'the debt is due on the day of the click, not of the bill', 'WS',
     [('    local dueDay = self.pendingSalary.issuedDay\n    self.pendingSalary = nil\n\n    -- WC-166: the part', '    local dueDay = self:_calendarDay()\n    self.pendingSalary = nil\n\n    -- WC-166: the part', 1)]),
    ('M37', 'the request event is not guarded (Courseplay starts)', 'DEBT',
     [('        AIJobStartRequestEvent.wcWageDebtRun = true\n', '        AIJobStartRequestEvent.wcWageDebtRun = true\n        if true then return end\n', 1)]),
    ('M38', 'AutoDrive is looked up as a plain global', 'DEBT',
     [('    local im = (type(adEnv) == "table" and adEnv.ADInputManager) or ADInputManager\n', '    local im = ADInputManager\n', 1)]),
    ('M43', "AutoDrive is looked up in our own _G (the 19276c6..b0cdfcd build)", 'DEBT',
     [('    local realG = (getfenv ~= nil and getfenv(0)) or _G\n', '    local realG = _G\n', 1)]),
    ('M39', 'a debt this machine cannot pay still blocks', 'DEBT',
     [('    if farmId == nil or farmId ~= self:_debtFarmId() then return false end\n', '', 1)]),
    ('M40', 'a skipped block day shows no notice', 'DEBT',
     [('            elseif today >= blockDay and e.blockedDay == nil then\n', '            elseif today == blockDay and e.blockedDay == nil then\n', 1)]),
    ('M41', 'a damaged due day is read as day 0', 'DEBT',
     [('        if dueDay <= 0 then dueDay = self:_calendarDay() or 1 end  -- a damaged row gets its full grace\n', '', 1)]),
    ('M42', 'the refusal in the request event is not the engine state', 'DEBT',
     [('AIJobStartRequestEvent.newServerToClient(AIJobFieldWork.START_ERROR_NO_PERMISSION, jobTypeIndex)', 'AIJobStartRequestEvent.newServerToClient(0, jobTypeIndex)', 1)]),
    ('M35', "a client can press the roster panel's Pay", 'PANEL',
     [('        if not self:_isServer() then\n            self.infoMsg = "Only the host can pay the wages owed"\n', '        if false then\n            self.infoMsg = "Only the host can pay the wages owed"\n', 1)]),
    ('M36', 'the console command pays with nothing checked', 'GUI',
     [('    if owed == nil then\n        return "No wages are owed"\n    end\n    local paid, reason = ws:payWageDebt(farmId)\n    if paid then\n        return string.format("Paid', '    local paid, reason = ws:payWageDebt(farmId)\n    if paid then\n        return string.format("Paid', 1)]),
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
    proc = subprocess.run(["node", "run-tests.mjs"], cwd=HERE, capture_output=True, text=True)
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
            return None, "needle found %d time(s), expected %d: %r" % (n, count, needle[:60])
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
            print("  %-60s MUTATION DID NOT APPLY (%s)" % (label, why or "no change"))
            continue
        shutil.copyfile(path, path + ".bak")
        try:
            write(path, mutated)
            mp, mf, mcrash, mtail = run_bar()
        finally:
            shutil.copyfile(path + ".bak", path)
            os.remove(path + ".bak")
        if mf is None:
            print("  %-60s DID NOT RUN\n%s" % (label, mtail))
            survived.append(label)
        elif mcrash:
            killed += 1
            print("  %-60s KILLED (the bar crashed: %s)" % (label, mtail))
        elif mf > 0:
            killed += 1
            print("  %-60s KILLED (%d red)" % (label, mf))
        else:
            survived.append(label)
            print("  %-60s SURVIVED" % label)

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
