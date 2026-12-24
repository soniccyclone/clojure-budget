# CUJ document: Payday unit mismatch

Derived from `spec.md` in this directory. One CUJ per actor-outcome
pair — three pairs, three slices. Test names follow the repo's
fiveam convention (`test/domain.lisp`, `test/routes.lisp`); every
money pin was verified against the live function by the probes in
`repl/` (see `ledger.md`).

---

## CUJ-01: Owner presses Pay Day; the paycheck lands in paycheck units

**Actor:** budget owner
**Trigger:** presses Pay Day (POST /payday) against an income source
**Journey:**
1. Owner presses Pay Day; the route validates source ownership and
   date shape as today, then calls `process-payday`.
2. `process-payday` reads the paycheck's own timeframe — the column
   one word away in the SELECT it never read — and converts every
   active envelope's target from its own timeframe into paycheck
   units at the one place the fill list is built, via
   `rescale-amount`, the app's existing rate-preserving conversion.
   A comment at that place names the intent.
3. `allocate-paycheck` runs exactly as it always has: sequential
   fill in creation order, residue to Surplus, zero allocations
   dropped. It gains one docstring line stating that targets arrive
   already converted; its signature and pure contract do not move.
4. Owner observes leftover reflecting converted allocations: every
   envelope whose converted target fits is funded, residue lands in
   Surplus.

**Tests to create:**

| Test | Input | Assertion | Informed by |
| --- | --- | --- | --- |
| `process-payday-converts-the-postmortem-scenario` | the database's own numbers: 427960¢ biweekly paycheck; monthly envelopes 129260 / 126000 / 20192 / 271777 / 159263 (Σ 706492) | leftover is 60321 / 58800 / 9423 / 126829 / 74323 and Surplus catches the 98264¢ residue | REPL: probe 1 reproduced the starvation; probe 2 verified every pin |
| `process-payday-pins-the-rounding-drift` | three monthly envelopes of 100000¢ each against a 200000¢ biweekly paycheck | each envelope gets 46667¢ — Σ 140001¢, one real cent above the exact 140000¢ — and Surplus catches 59999¢ | REPL: probe 2 |
| `process-payday-converts-across-the-timeframe-grid` | three scenarios in one test, one user each: yearly envelope 36500¢ vs biweekly paycheck; biweekly envelope 20000¢ vs monthly paycheck; monthly envelope 12345¢ vs monthly paycheck | every envelope receives its converted target — 1400¢ (×14/365), 42857¢ (×30/14), and 12345¢ (identity) — the legal range's both extremes plus the free case | REPL: probe 2 |
| `process-payday-fills-the-envelopes` *(updated in place)* | the existing scenario: biweekly paycheck 200000¢; weekly envelopes Fun 50000, Gas 10000 | converted expectations: Fun 100000, Gas 20000, Surplus 80000; credits (100000 20000 80000) | |
| `process-payday-twice-accumulates` *(updated in place)* | two presses of the same scenario | Fun at 200000¢ after two presses | |
| `process-payday-over-subscribed-pays-nothing-extra` *(updated in place)* | weekly envelopes 70000 / 50000 / 10000 → converted 140000 / 100000 / 20000 against the same 200000¢ paycheck | early fills 140000, second partial 60000, tail starves, no residue, Surplus untouched — the test's shape preserved, numbers right | REPL: probe 3 showed the raw shape (70000/50000/10000 + 70000 residue) the rewrite replaces |

The pure `allocate-paycheck` suite survives byte-identical: the
function it tests did not change.

**Done when:** the tests above pass. Every one is red against the
current code when written — the new tests because the conversion does
not exist, the updated ones because they pin converted numbers the
raw code does not produce.

**Depends on:** — (first slice)

**Beads:** clojure-budget-0eq

---

## CUJ-02: Owner opens the budgets page; the demand math is on the page

**Actor:** budget owner
**Trigger:** opens /budgets (GET)
**Journey:**
1. Owner opens the budgets page; the GET route and every PRG redirect
   stay untouched.
2. `render-budgets-page` asks the domain for what the envelopes ask
   for, per income source: `paycheck-demand` sums the active envelope
   targets converted to that paycheck's units, excluding the surplus
   envelope — its target is ignored at allocation, and the block tells
   the truth about what Pay Day will do, not what the envelopes
   nominally ask.
3. Each income card renders the demand in paycheck units next to the
   paycheck amount — "your envelopes ask for $3296.96 per paycheck;
   your paycheck is $4279.60" — and, when demand over-subscribes the
   paycheck, an overage flag with the overage. Zero JavaScript: plain
   server-rendered HTML in the existing card style.

**Tests to create:**

| Test | Input | Assertion | Informed by |
| --- | --- | --- | --- |
| `paycheck-demand-excludes-surplus-and-converts` | the postmortem's monthly envelopes (Σ 706492¢) against a biweekly paycheck, plus a surplus envelope carrying a fat target and a soft-deleted envelope carrying a fat target | demand answers 329696¢ — surplus and deleted envelopes excluded | REPL: probe 2 verified 329696; spec: surplus exclusion |
| `budgets-page-shows-demand-per-income-source` | GET /budgets for a user with the 427960¢ biweekly paycheck and the postmortem's monthly envelopes | the rendered page contains "$3296.96" next to the paycheck amount | |
| `budgets-page-flags-over-subscription` | GET /budgets for a user whose envelopes demand 280000¢ per paycheck (two monthly envelopes of 300000¢ → 140000¢ each) against a 200000¢ biweekly paycheck | the page flags the over-subscription with the 80000¢ overage ("$800.00") | |

**Done when:** the tests above pass. All must be red when created —
the helper does not exist, and the page renders no demand math today
(probe 3: four searches, all NIL).

**Beads:** clojure-budget-xt5

---

## CUJ-03: Owner presses Pay Day on an old ledger; history stays history

**Actor:** budget owner
**Trigger:** presses Pay Day after the fix lands, on a ledger that
already holds the 2026-12-23 wrong-unit rows
**Journey:**
1. Owner presses Pay Day on a ledger whose earlier presses credited
   raw monthly numbers (Tithe 129260, Mortgage's 152508 partial).
2. The old rows are facts and stay: no migration, no rewrite, no
   correction — transactions are facts (plan decision 4).
3. The new press allocates in paycheck units.
4. Owner observes: the era rows intact to the cent, the new rows
   converted, leftover the live sum across both eras.

**Tests to create:**

| Test | Input | Assertion | Informed by |
| --- | --- | --- | --- |
| `process-payday-leaves-history-intact` | a scratch ledger seeded with the postmortem's five monthly envelopes and Surplus, plus the era's own payday row and its four credits (129260 / 126000 / 20192 / 152508, Mortgage's partial among them), then one fixed press of the same source | the seeded rows survive byte-identical — same amounts, same count — while the new press writes its own six transaction rows: 60321 / 58800 / 9423 / 126829 / 74323, Surplus catching 98264 | REPL: probe 1 reproduced the era's exact shape; plan decision 4 |

**Done when:** the test above passes. It must be red when created —
against the current code the new press re-credits raw numbers.

**Depends on:** CUJ-01 — the outcome is CUJ-01's fix observed on a
seeded ledger.

**Beads:** clojure-budget-yyq

---

Operational verification that is not a suite test, carried from the
plan's Verification section: `budget.db` provably untouched — a
read-only dump before and after the change, diffed (the probes in
`repl/` never opened it; they run on a scratch database only). The
final verification is the owner pressing Pay Day — that press is
theirs to make.
