#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""the roster wage line names the skill cut and the fatigue surcharge: does the bar catch the wrong fixes?

14 mutants, each a plausible wrong version, and each must send WC-wage-surcharge_label_entry_test.lua RED:

  M1  the old label: the net difference called skill                     N1 E2 F1 C1
  M2  the net difference renamed fatigue (option A)                      E1 E2 M1 L1
  M3  the skill part dropped                                             E1 E2 M1 L1
  M4  the fatigue part measured from the base, not the levelled rate     E2 C1
  M5  the level factor ignored (leveled = base)                          E1 E2 M1 L1
  M6  the level read off by one                                          E1 E2 M1 L1 N1
  M7  the rates not cut first: parts from the exact rates                E1 E2 M1 X1e
  M8  the sign lost: every part printed with a plus                      E1 E2 M1 L1
  M9  the skill part with its sign flipped                               E1 E2 M1 L1
  M10  the shown rate is the levelled rate, not effRate                  N1 E2 F1 C1
  M11  the parts are drawn on their own, without the bracket             N1 E1 E2
  M12  a missing level read as Legendary                                 X1c
  M13  the rates rounded half up, not cut as formatMoney prints them     N1 E1 E2 M1 F1 X1e
  M14  no tolerance: the client's float32 rates straddle a whole amount  X1f

Each mutant is a plausible wrong version of the wage line: the old label, a net figure
under a new name, the parts taken from the wrong values, the Master rule repeated
wrongly, the rounding dropped, a sign lost, or the rates rounded unlike the rest of the
mod.

Selection: run-tests.mjs (the whole suite). A stale .bak next to a source means an earlier run was
killed mid-mutant; the script refuses to start until it is restored by hand.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256.
A mutation that fails to apply aborts rather than reporting a survivor. A bar that
crashes (a Lua error) counts as red, and its line is printed.

Run from tools/test:  python3 mutate_wc_wage_surcharge_label.py   (--list prints the ids; --only M1,M3 runs some)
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
BAR = 'WC-wage-surcharge_label_entry_test.lua'
SELECT = []
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
FILES = {
    "PANEL": os.path.join(ROOT, *['src', 'gui', 'WCRosterPanel.lua']),
}

# (id, what it does, file key, [(needle, replacement, exact count), ...])
MUTATIONS = [
    ('M1', 'the old label: the net difference called skill', 'PANEL',
     [('        if leveled ~= base then parts[#parts + 1] = "skill " .. signed(leveled - base) end\n', '        if eff ~= base then parts[#parts + 1] = "skill " .. signed(eff - base) end\n', 1), ('        if eff ~= leveled then parts[#parts + 1] = "fatigue " .. signed(eff - leveled) end\n', '', 1)]),
    ('M2', 'the net difference renamed fatigue (option A)', 'PANEL',
     [('        if leveled ~= base then parts[#parts + 1] = "skill " .. signed(leveled - base) end\n', '', 1), ('        if eff ~= leveled then parts[#parts + 1] = "fatigue " .. signed(eff - leveled) end\n', '        if eff ~= base then parts[#parts + 1] = "fatigue " .. signed(eff - base) end\n', 1)]),
    ('M3', 'the skill part dropped', 'PANEL',
     [('        if leveled ~= base then parts[#parts + 1] = "skill " .. signed(leveled - base) end\n', '', 1)]),
    ('M4', 'the fatigue part measured from the base, not the levelled rate', 'PANEL',
     [('        if eff ~= leveled then parts[#parts + 1] = "fatigue " .. signed(eff - leveled) end\n', '        if eff ~= leveled then parts[#parts + 1] = "fatigue " .. signed(eff - base) end\n', 1)]),
    ('M5', 'the level factor ignored (leveled = base)', 'PANEL',
     [('        local leveled = whole((d.baseRate or 0) * (WorkerSystem.LEVEL_WAGE_FACTOR[d.level or 1] or 1.0))\n', '        local leveled = base\n', 1)]),
    ('M6', 'the level read off by one', 'PANEL',
     [('        local leveled = whole((d.baseRate or 0) * (WorkerSystem.LEVEL_WAGE_FACTOR[d.level or 1] or 1.0))\n', '        local leveled = whole((d.baseRate or 0) * (WorkerSystem.LEVEL_WAGE_FACTOR[(d.level or 1) + 1] or 1.0))\n', 1)]),
    ('M7', 'the rates not cut first: parts from the exact rates', 'PANEL',
     [('    local function whole(v) return v < 0 and math.ceil(v - 0.001) or math.floor(v + 0.001) end\n', '    local function whole(v) return v end\n', 1)]),
    ('M8', 'the sign lost: every part printed with a plus', 'PANEL',
     [('    local function signed(v) return (v < 0 and "-" or "+") .. fmt(math.abs(v)) end\n', '    local function signed(v) return "+" .. fmt(math.abs(v)) end\n', 1)]),
    ('M9', 'the skill part with its sign flipped', 'PANEL',
     [('        if leveled ~= base then parts[#parts + 1] = "skill " .. signed(leveled - base) end\n', '        if leveled ~= base then parts[#parts + 1] = "skill " .. signed(base - leveled) end\n', 1)]),
    ('M10', 'the shown rate is the levelled rate, not effRate', 'PANEL',
     [('        eff = whole(d.effRate)\n', '        eff = whole((d.baseRate or 0) * (WorkerSystem.LEVEL_WAGE_FACTOR[d.level or 1] or 1.0))\n', 1)]),
    ('M11', 'the parts are drawn on their own, without the bracket', 'PANEL',
     [('        wageStr = wageStr .. "  (" .. table.concat(parts, ", ") .. ")"\n', '        wageStr = wageStr .. "  " .. table.concat(parts, ", ")\n', 1)]),
    ('M12', 'a missing level read as Legendary', 'PANEL',
     [('        local leveled = whole((d.baseRate or 0) * (WorkerSystem.LEVEL_WAGE_FACTOR[d.level or 1] or 1.0))\n', '        local leveled = whole((d.baseRate or 0) * (WorkerSystem.LEVEL_WAGE_FACTOR[d.level or 4] or 1.0))\n', 1)]),
    ('M13', 'the rates rounded half up, not cut as formatMoney prints them', 'PANEL',
     [('    local function whole(v) return v < 0 and math.ceil(v - 0.001) or math.floor(v + 0.001) end\n', '    local function whole(v) return math.floor(v + 0.5) end\n', 1)]),
    ('M14', "no tolerance: the client's float32 rates straddle a whole amount", 'PANEL',
     [('    local function whole(v) return v < 0 and math.ceil(v - 0.001) or math.floor(v + 0.001) end\n', '    local function whole(v) return v < 0 and math.ceil(v) or math.floor(v) end\n', 1)]),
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
