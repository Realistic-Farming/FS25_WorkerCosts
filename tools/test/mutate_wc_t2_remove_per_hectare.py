#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""WC-T2: the Per Hectare cost mode is removed: does the bar catch the wrong fixes?

26 mutants, each a plausible wrong version, and each must send WC-T2-remove_per_hectare_test.lua RED:

  M1  setCostMode stores the value it is given (the old setter)                                    S1, B3 with M5
  M2  the mode name says Per Hectare for a 2                                                       S3
  M3  a saved 2 is flagged but kept                                                                F1 F4 B1
  M4  a saved 2 becomes 1 with no flag                                                             F1 M1
  M5  the bill prices a 2 per hectare again (no area: 0)                                           B1 B2
  M6  the estimate prices a 2 per hectare again                                                    B4
  M7  the snapshot computes isHourly from the setting                                              P8
  M8  the snapshot carries the raw costMode                                                        P8
  M9  the PDA page shows the Cost Mode row                                                         P3
  M10  the PDA rows under it do not move (a gap)                                                   P3
  M11  the PDA step is a fixed value, not read from the layout: the rows move again at every open  P3 (second open)
  M12  no notice                                                                                   M1 M4
  M13  the notice on a dedicated server too                                                        M2
  M14  the notice at every frame (the flag is not cleared)                                         M1
  M15  the notice before the mission has started                                                   M1
  M24  the notice while the mod is off (shown before the enabled check)                            M4
  M16  an area-only saved row is dropped with no log line                                          U1
  M17  the save still writes a hectare value                                                       U3
  M18  the settings screen keeps a cost mode row with a raw assignment                             P1
  M19  the wage settings tab keeps a cost mode handler                                             P2
  M20  the console command stores the value                                                        P5
  M21  the SettingsHub keeps the cost mode row                                                     P6
  M22  the SettingsHub onChange stores the value raw                                               P6
  M23  the server's check accepts 2 (the old validator)                                            P7, MAINT-290 V1
  M25  the notice goes through the payment popup toggle (hidden when popups are off)               M1b
  M26  the removal line is logged at every read of the file                                        M1c

M1 to M4 undo the one-value rule and the load migration; M5 and M6 put the per-hectare
price back in the bill and the estimate; M7 and M8 compute the snapshot from the
settings again (P8; the wire round trips are MAINT-271 T2); M9 to M11 break the shared
PDA page; M12 to M15 and M24 to M26 break the notice; M16 and M17 the saved rows; M18 to
M23 put a writer of 2 back. The selection is the whole suite, so MAINT-271 and MAINT-290
count too.

Selection: run-tests.mjs (the whole suite). A stale .bak next to a source means an earlier run was
killed mid-mutant; the script refuses to start until it is restored by hand.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256.
A mutation that fails to apply aborts rather than reporting a survivor. A bar that
crashes (a Lua error) counts as red, and its line is printed.

Run from tools/test:  python3 mutate_wc_t2_remove_per_hectare.py   (--list prints the ids; --only M1,M3 runs some)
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
BAR = 'WC-T2-remove_per_hectare_test.lua'
SELECT = []
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
FILES = {
    "SET": os.path.join(ROOT, *['src', 'settings', 'Settings.lua']),
    "WS": os.path.join(ROOT, *['src', 'WorkerSystem.lua']),
    "WM": os.path.join(ROOT, *['src', 'WorkerManager.lua']),
    "UW": os.path.join(ROOT, *['src', 'WorkerUnsettledWages.lua']),
    "UI": os.path.join(ROOT, *['src', 'settings', 'WorkerSettingsUI.lua']),
    "GUI": os.path.join(ROOT, *['src', 'settings', 'WorkerSettingsGUI.lua']),
    "HUB": os.path.join(ROOT, *['src', 'settings', 'SettingsHubBridge.lua']),
    "TAB": os.path.join(ROOT, *['src', 'gui', 'WCWageSettingsFrame.lua']),
    "PDA": os.path.join(ROOT, *['src', 'gui', 'WcRfPdaGuest.lua']),
}

# (id, what it does, file key, [(needle, replacement, exact count), ...])
MUTATIONS = [
    ('M1', 'setCostMode stores the value it is given (the old setter)', 'SET',
     [('    self.costMode = Settings.COST_MODE_HOURLY\nend\n\n---@return string\nfunction Settings:getCostModeName()\n', '    self.costMode = mode\nend\n\n---@return string\nfunction Settings:getCostModeName()\n', 1)]),
    ('M2', 'the mode name says Per Hectare for a 2', 'SET',
     [('    return "Hourly"   -- WC-T2: the only cost mode\n', '    return self.costMode == 2 and "Per Hectare" or "Hourly"\n', 1)]),
    ('M3', 'a saved 2 is flagged but kept', 'SET',
     [('        self.costMode = Settings.COST_MODE_HOURLY\n        self.migratedFromPerHectare = true\n', '        self.migratedFromPerHectare = true\n', 1)]),
    ('M4', 'a saved 2 becomes 1 with no flag', 'SET',
     [('        self.costMode = Settings.COST_MODE_HOURLY\n        self.migratedFromPerHectare = true\n', '        self.costMode = Settings.COST_MODE_HOURLY\n', 1)]),
    ('M5', 'the bill prices a 2 per hectare again (no area: 0)', 'WS',
     [('    local cost = baseRate * hoursWorked\n', '    local cost = (self.settings.costMode == 2) and 0 or baseRate * hoursWorked\n', 1)]),
    ('M6', 'the estimate prices a 2 per hectare again', 'WS',
     [('        total = total + self:calculateLaborCost(w, intervalHours, 0, rosterWorker, dailyHours)\n', '        total = total + ((self.settings.costMode == 2) and 0 or self:calculateLaborCost(w, intervalHours, 0, rosterWorker, dailyHours))\n', 1)]),
    ('M7', 'the snapshot computes isHourly from the setting', 'WM',
     [('            isHourly        = true,\n', '            isHourly        = (settings and settings.costMode == 1) and true or false,\n', 1)]),
    ('M8', 'the snapshot carries the raw costMode', 'WM',
     [('            costMode             = Settings.COST_MODE_HOURLY,   -- WC-T2: the only cost mode\n', '            costMode             = settings and settings.costMode or 1,\n', 1)]),
    ('M9', 'the PDA page shows the Cost Mode row', 'PDA',
     [('    hideCostModeRow(container)\n', '', 1)]),
    ('M10', 'the PDA rows under it do not move (a gap)', 'PDA',
     [('            el:setPosition(el.position[1], el.position[2] + step)\n', '            el:setPosition(el.position[1], el.position[2])\n', 1)]),
    ('M11', 'the PDA step is a fixed value, not read from the layout: the rows move again at every open', 'PDA',
     [('    local step = lblMode.position[2] - lblLevel.position[2]\n', '    local step = 52\n', 1)]),
    ('M12', 'no notice', 'WS',
     [('            g_currentMission.hud:showBlinkingWarning(text, 4000)\n', '            local _ = text\n', 1)]),
    ('M13', 'the notice on a dedicated server too', 'WS',
     [('    if g_client ~= nil and g_currentMission.isMissionStarted == true and self.settings:takePerHectareMigration() then\n', '    if g_currentMission.isMissionStarted == true and self.settings:takePerHectareMigration() then\n', 1)]),
    ('M14', 'the notice at every frame (the flag is not cleared)', 'SET',
     [('    self.migratedFromPerHectare = nil\n    return true\n', '    return true\n', 1)]),
    ('M15', 'the notice before the mission has started', 'WS',
     [('    if g_client ~= nil and g_currentMission.isMissionStarted == true and self.settings:takePerHectareMigration() then\n', '    if g_client ~= nil and self.settings:takePerHectareMigration() then\n', 1)]),
    ('M24', 'the notice while the mod is off (shown before the enabled check)', 'WS',
     [('function WorkerSystem:update(dt)\n', 'function WorkerSystem:update(dt)\n    if g_client ~= nil and g_currentMission ~= nil and g_currentMission.isMissionStarted == true and self.settings:takePerHectareMigration() then self:showNotification("Worker Costs", Settings.perHectareRemovedText()) end\n', 1)]),
    ('M16', 'an area-only saved row is dropped with no log line', 'UW',
     [('        if hours <= 0 and hectares > 0 then\n', '        if false then\n', 1)]),
    ('M17', 'the save still writes a hectare value', 'UW',
     [('            xmlFile:setFloat(rkey .. "#hours", hours or 0)\n', '            xmlFile:setFloat(rkey .. "#hours", hours or 0)\n            xmlFile:setFloat(rkey .. "#hectares", 0)\n', 1)]),
    ('M18', 'the settings screen keeps a cost mode row with a raw assignment', 'UI',
     [('    local wageOptions = {\n', '    self.costModeOption = UIHelper.createMultiOption(layout, "wc_costmode", "wc_costmode", { "Hourly", "Per Hectare" }, self.settings.costMode, function(val) self.settings.costMode = val; self.settings:save() end)\n    local wageOptions = {\n', 1)]),
    ('M19', 'the wage settings tab keeps a cost mode handler', 'TAB',
     [('    if self.optWageLevel then\n        self.optWageLevel.onClickCallback', '    if self.optCostMode then\n        self.optCostMode.onClickCallback = function() g_WorkerManager.settings.costMode = self.optCostMode:getState() end\n    end\n    if self.optWageLevel then\n        self.optWageLevel.onClickCallback', 1)]),
    ('M20', 'the console command stores the value', 'GUI',
     [('function WorkerSettingsGUI:consoleCommandSetCostMode(mode)\n', 'function WorkerSettingsGUI:consoleCommandSetCostMode(mode)\n    if g_WorkerManager then g_WorkerManager.settings.costMode = tonumber(mode) end\n', 1)]),
    ('M21', 'the SettingsHub keeps the cost mode row', 'HUB',
     [('        { id = "wageLevel",', '        { id = "costMode", type = "enum", default = s.costMode, adminOnly = true, values = { 1, 2 }, label = "Cost Mode" },\n        { id = "wageLevel",', 1)]),
    ('M22', 'the SettingsHub onChange stores the value raw', 'HUB',
     [('        s:setCostMode(value)   -- WC-T2: not a hub row any more; a stray call still stores Hourly\n', '        s[key] = value\n', 1)]),
    ('M23', "the server's check accepts 2 (the old validator)", 'WM',
     [('    costMode             = function(v) return v == Settings.COST_MODE_HOURLY end,', '    costMode             = function(v) return v == 1 or v == 2 end,', 1)]),
    ('M25', 'the notice goes through the payment popup toggle (hidden when popups are off)', 'WS',
     [('            g_currentMission.hud:showBlinkingWarning(text, 4000)\n', '            self:showNotification("Worker Costs", text)\n', 1)]),
    ('M26', 'the removal line is logged at every read of the file', 'SET',
     [('        if not self.migratedFromPerHectare then   -- one line, also if the file is read twice in a load\n', '        if true then\n', 1)]),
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
