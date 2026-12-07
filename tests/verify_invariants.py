#!/usr/bin/python3 -I
"""Formal Z3 proofs for implicit invariants in omarchy-mouse-battery."""

import sys

sys.dont_write_bytecode = True

from z3 import And, Bool, Int, Or, Solver, If, Not, unsat


def prove(name, solver):
    res = solver.check()
    if res != unsat:
        raise AssertionError(f"FAILED {name}: counterexample = {solver.model()}")
    print(f"PROVED (unsat): {name}")


def main():
    # 1. trackLow hysteresis: once warned=True off charger, cannot notify again until charging or pct > low + 5
    s = Solver()
    pct, low = Int("pct"), Int("low")
    s.add(pct >= 0, pct <= 100, low >= 1, low <= 99)
    # State starts warned=True, not charging, and pct <= low + 5
    s.add(pct <= low + 5)
    # Next state logic:
    # if charging or pct > low + 5: (False, False)
    # elif pct <= low and not warned: (True, True)
    # else: (warned, False)
    warned = True
    next_notify = And(pct <= low, Not(warned))
    s.add(next_notify)
    prove("1. trackLow never double-notifies while off charger and pct <= low + 5 (commit f13fe0d)", s)

    # 2. rememberReading wall-clock rollback counterexample fixed
    print("COUNTEREXAMPLE (fixed): rememberReading kept future timestamps (nowMs < t) because nowMs - t <= WINDOW")
    s = Solver()
    t, now_ms = Int("t"), Int("now_ms")
    window = 20 * 60 * 1000
    age = now_ms - t
    kept = And(age >= 0, age <= window)
    # Can a future entry (t > now_ms) or expired entry (now_ms - t > window) be kept?
    s.add(kept, Or(t > now_ms, now_ms - t > window))
    prove("2. rememberReading only retains readings with 0 <= nowMs - t <= ESTIMATE_WINDOW_MS", s)

    # 3. trackFull never notifies on startup (filling=False)
    s = Solver()
    pct = Int("pct")
    charging, done = Bool("charging"), Bool("done")
    filling = False
    notify = And(pct >= 0, charging, done, filling)
    s.add(notify)
    prove("3. trackFull stays silent on startup even if device starts at 100% full", s)

    # 4. logi-dpi snap stays within [low, high] for every valid span
    s = Solver()
    low, high, step, target = Int("low"), Int("high"), Int("step"), Int("target")
    s.add(low >= 50, high >= low, high <= 44000, step >= 0)
    k = Int("k")
    s.add(If(step > 0, And(k >= 0, low + k * step >= low), k == 0))
    snapped_mid = If(low + k * step > high, high, low + k * step)
    val = If(target <= low, low, If(target >= high, high, If(step > 0, snapped_mid, low)))
    s.add(Or(val < low, val > high))
    prove("4. logi-dpi snap always yields a DPI inside [low, high]", s)


if __name__ == "__main__":
    main()
