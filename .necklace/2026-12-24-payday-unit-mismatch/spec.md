# Payday unit mismatch: biweekly paycheck, monthly targets, no conversion

Plan of record: `plans/2026-12-24-payday-math-postmortem.org` (committed
2026-12-24). Items 1 and 2 of that document ship as one change; item 3
(percent allocation) stays deferred to its own plan.

## The problem

The app's paycheck is denominated in biweekly units and the budget
targets in monthly units, and the payday path compared them raw: no
conversion, no factor, no unit check. Dimensional analysis, flunked.

The evidence is the real database and a live reproduction of it. On
2026-12-23 the owner pressed Pay Day twice against a 427960¢ biweekly
paycheck with fifteen monthly envelopes summing to 706492¢. The first
press credited four envelopes — Tithe 129260, Preston and Martina
126000, LightSys 20192, Mortgage 152508 (a capped partial) — starved
ten more to zero, left Surplus at zero, and Mortgage's cumulative two
presses (305016¢) punched 33239¢ through its own monthly target. The
credits summed to exactly the paycheck: correct addition of
wrongly-scaled numbers. Probe 1 of this change reproduced the whole
autopsy on a scratch database, to the cent (`repl/01-reproduce.lisp`).

Correctly scaled, the same scenario funds everything: 706492 × 14/30
≈ 329696¢ of demand against a 427960¢ paycheck, every envelope paid,
98264¢ landing in Surplus. Probe 2 verified every one of those numbers
against the live conversion function — all pins hold.

The second defect is adjacent and silent: nothing anywhere sums
targets against income. The over-subscription (165% of income) was
visible only in the database, which is where bugs go to hide. Probe 3
confirmed the budgets page shows no demand math at all.

## Actors

- The budget owner — the single user of this single-machine app: the
  one who presses Pay Day and reads the budgets page.
- The next maintainer — whoever reads this code when the units question
  comes up again.

## Actor-outcome pairs

| Actor | Must be able to observe |
| --- | --- |
| Budget owner | A Pay Day press allocates in paycheck units: every envelope whose converted target fits the paycheck is funded, the residue lands in Surplus, and nothing starves while demand fits income. |
| Budget owner | The budgets page shows, per income source, what the envelopes ask for in that paycheck's units next to the paycheck amount — and flags over-subscription when demand exceeds it. |
| Budget owner | The two wrong-unit presses of 2026-12-23 remain in the ledger exactly as written: the fix changes the next press, not history. |
| Next maintainer | The conversion is discoverable at exactly one place in the payday path, with a comment naming the intent — not smeared across the allocator. |

## Constraints

- `budget.db` is real data and read-only to this work, always. The fix
  changes the next press, not the ledger's memory (plan decision 4;
  standing repo rule).
- Zero-JS baseline: the JS-on and JS-off experiences are byte-identical;
  every interaction is a plain form or link, every chart and block
  server-rendered (AGENTS.md repo standard).
- The allocation rule itself does not change: sequential fill in
  creation order, residue to Surplus, zero allocations dropped, the
  surplus envelope's target ignored. That design was fine; it was
  handed wrong numbers (plan, "What stays untouched").
- The allocator's pure contract and its existing test suite survive
  unchanged — byte-identical (plan decision 2).
- One source of truth per rule: the days convention stays where it is,
  and the conversion is the app's existing rate-preserving one — no new
  money math (plan decision 2; AGENTS.md).
- Rounding drift is accepted, pinned, and absorbed by Surplus.
  Penny-exact allocation was rejected (plan decision 3).
- The same-date double press stays unguarded: deliberate, correct
  (plan decision 5).
- Percent allocation is out of scope; it changes the fill rule's
  semantics and a bug fix does not smuggle in a redesign (plan
  decision 1).
- The deliverable is a pull request from the feature branch
  `payday-unit-fix` into `common-lisp`; that branch stays clean until
  the PR lands (plan, Process section).

## Approach

**The unit fix.** The payday path reads the paycheck's own timeframe —
the column one word away in the query it never read — and converts
every envelope target from its own timeframe into paycheck units at the
single place the fill list is built, using the app's existing
rate-preserving conversion. The allocator keeps its signature, its pure
contract, and its tested behavior; it gains one line of docstring
stating that targets arrive already converted. The conversion is a
caller's job, stated once, commented once.

**The visibility.** A domain-level answer — per income source, the sum
of active envelope targets converted to that paycheck's units, the
surplus envelope excluded because its target is ignored at allocation —
is computed server-side and rendered in the budgets page's income
section, in the existing card style: demand next to paycheck amount,
with an overage flag when the envelopes over-subscribe the paycheck.
Plain server-rendered HTML; the GET route and every redirect stay
untouched. The addition that should have existed from day one, on the
page where it would have been seen.

**The tests.** Money math gets tested like money math deserves. The
postmortem's own scenario becomes the regression test — every
allocation hand-pinned, half-up, Σ 329696 against 427960 with 98264 to
Surplus; its headstone and its proof. The one-cent drift of three
100000¢ envelopes is pinned exactly. The legal timeframe range is
pinned at both extremes — yearly against biweekly, biweekly against
monthly — and same-timeframe identity gets pinned for free. The
existing payday tests are recomputed under the conversion with their
shapes preserved: early fills, second partial, starved tail, no
residue.

**Verification.** Full test suite green. `budget.db` provably
untouched: a read-only dump before and after, diffed. The budgets page
renders the postmortem's own arithmetic. The final verification is the
owner pressing Pay Day — that press is theirs to make.
