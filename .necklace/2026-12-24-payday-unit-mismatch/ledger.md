# Ledger — payday unit mismatch

Working record for the change specced in
`plans/2026-12-24-payday-math-postmortem.org` (committed 2026-12-24,
commit `5a26ab3`, process correction `f71d1bf`). That document is the
plan of record and holds the five settled decisions; this ledger holds
the research, the findings, and the judgment calls made while proving
the plan against live behavior.

Started 2026-12-24 on branch `payday-unit-fix`. Go-ahead given the
same day, non-interactive: run the necklace pipeline through to a PR
into `common-lisp`.

Ground rules carried from the plan: `budget.db` is read-only and never
entering this work — every probe runs against a scratch database.

## Research log

### Probe 1 — does the bug reproduce on a live process?

Question: the postmortem says `process-payday` compares monthly target
cents against a biweekly paycheck raw. If that is true, a scratch
database holding the postmortem's own numbers (income `work` 427960¢
biweekly; monthly targets Tithe 129260, Preston and Martina 126000,
LightSys 20192, Mortgage 271777, a 159263¢ stand-in for envelopes
5–14; Σ 706492) reproduces the starvation exactly.

What would prove me wrong: the code converting correctly — Mortgage
would receive 126829¢ and Surplus the 98264¢ residue. Anything else
means the postmortem's model of the code is wrong somewhere.

Script: `repl/01-reproduce.lisp`. Scratch DB
`/tmp/budget-necklace-probe.db`, schema applied fresh, real
`process-payday` end to end.

Result, 2026-12-24: the bug reproduces to the cent. One press credits
Tithe 129260, P&M 126000, LightSys 20192, Mortgage 152508 (capped
partial), the 159263¢ tail envelope 0, Surplus 0; the four credits sum
to exactly 427960 — correct addition of wrongly-scaled numbers, the
postmortem's own phrase, live in the process. The falsifier (Mortgage
126829, Surplus 98264) did not fire: nothing converts. The postmortem's
model of the code is right.

### Probe 2 — every pinned number the plan asserts, checked against the live function

Question: the plan pins exact cents for every test it intends to
write. If `rescale-amount` disagrees with a single pin, the plan's
arithmetic is wrong somewhere.

What would prove me wrong: any pin that comes back different.

Script: `repl/02-conversion-math.lisp`. Pure calls, no database.

Result, 2026-12-24: every pin holds.

- Regression scenario, monthly→biweekly: Tithe 60321, P&M 58800,
  LightSys 9423, Mortgage 126829, tail 74323. Σ 329696; residue
  427960 − 329696 = 98264. The postmortem's numbers, to the cent.
- Drift pin: three 100000¢ monthly envelopes convert to 46667 apiece,
  Σ 140001 against an exact 140000 — one real cent of drift, exactly
  as the plan says, and the residue against a 200000¢ paycheck is
  59999.
- Timeframe grid: yearly→biweekly 36500→1400 (×14/365 exact),
  biweekly→monthly 20000→42857 (×30/14), same-timeframe identity
  12345→12345. Both extremes and the free case.
- The existing test scenario's numbers converted: Fun 100000, Gas
  20000, residue 80000; the over-subscribed trio 140000 / 100000 /
  20000.

No new questions. The plan's arithmetic is the function's arithmetic.

### Probe 3 — row shapes, over-subscription shape today, and the page gap

Question 1: the plan's fix sketch indexes the budget row as (id name
amount timeframe ...) and the income row as (id name amount
timeframe). If the live rows disagree, the sketch is wrong.

Question 2: the over-subscribed scenario (weekly 70000/50000/10000
against a 200000¢ biweekly paycheck) — what shape does it produce
TODAY, in raw units? The plan claims the fixed math gives
140000 / 60000 partial / 0 / 0 with no residue.

Question 3: does the budgets page show any demand-vs-paycheck math
today? (Item 2's gap.)

Script: `repl/03-shapes.lisp`. Scratch database, real renders.

Result, 2026-12-24:

1. Shapes match: budget row `(1 "Tithe" 129260 "monthly" "church"
   NIL)` — amount third, timeframe fourth, exactly where the fix
   sketch reaches. Income row `(1 "work" 427960 "biweekly")`. The
   column the payday path never reads is right there in the income
   row too.
2. Over-subscription today, raw: b1 70000 | b2 50000 | b3 10000 |
   surplus 70000. Nothing starves and a third of the paycheck wanders
   into Surplus — the wrong shape the plan's test rewrite exists to
   replace, and a second face of the same unit error: with raw numbers
   the app looks *generous*.
3. The budgets page contains none of "per paycheck", "demand", "ask
   for", "over-subscri" — all four searches come back NIL. The
   over-subscription that hid in the database for a month is still
   invisible on the page. Item 2's gap, confirmed live.

No new questions. Research stopped here: three rounds, and the last
round changed nothing.

## Judgment calls

- The plan is decision-complete — five decisions settled 2026-12-24
  with the user taking defaults across the board — and the research
  confirmed every one of its factual claims. The spec adopts the
  plan's decisions wholesale; there is nothing left to argue about
  at strategy level, and no judgment question reaches the user.
  Non-interactive run authorized the same day: pipeline through to a
  PR into `common-lisp`.
- Item 3 (percent allocation) stays deferred per decision 1. The
  probes found no reason to reopen it — the unit fix makes the
  current fill rule correct, which was always the claim.
- Scratch database only, every probe: `/tmp/budget-necklace-probe.db`,
  deleted after each run. `budget.db` was never opened by any script
  in this directory, before or after.

## CUJ stage

### Slicing judgment

The spec's third actor-outcome pair ("the two wrong-unit presses stay
in the ledger") became CUJ-03 with a real test: seed the era's rows by
hand, press again under the fix, assert the old rows survive
byte-identical while the new ones convert. That is decision 4 at suite
level — the operational face of the plan's dump-before/after-diff.

The spec's fourth pair — "next maintainer can discover the conversion
at one place" — moved to Constraints, not a CUJ. A code-reading
property has no app-observable test, and the CUJ template demands a
real input and assertion per row; a CUJ with a ceremonial test would
be worse than the constraint it paraphrases. The constraint cites plan
decision 2 and stays binding.

### Facts resolved for the test tables

- `format-dollars` renders `$3296.96` — no thousands separator, the
  plan's prose commas are prose. The page tests pin what the app's
  own formatter emits: "$3296.96", "$4279.60", "$800.00".
- Route tests ride `call-route` + `search` on the rendered body
  (test/routes.lisp convention); domain tests ride `with-test-db` +
  `leftover-cents` (test/domain.lisp convention). Test names follow
  the existing kebab-case fiveam style.
- The over-subscription flag's exact markup is an implementation
  choice; the test pins the observable: the overage on the page.
- The over-subscription pin: two monthly envelopes of 300000¢ convert
  to 140000¢ each, demand 280000¢ against a 200000¢ paycheck,
  overage 80000¢.

### Carried outside the suite

The plan's operational verification — `budget.db` dump-before/after
diffed, and the owner's own Pay Day press as the final verification —
is recorded at the foot of `cuj.md`. It is not a suite test and does
not become a bead; the probes' scratch-database discipline is the
in-suite guard.

## Beads breakdown

Three CUJs, three beads, one label each (`cuj:CUJ-NN`):

- `clojure-budget-0eq` — CUJ-01, P0 bug: the unit conversion.
- `clojure-budget-xt5` — CUJ-02, P1 feature: demand visibility.
- `clojure-budget-yyq` — CUJ-03, P1 task: history stays history.
  Depends on `clojure-budget-0eq` (the outcome is the fix observed on
  a seeded ledger), so `bd ready` correctly holds it back.

Graph exported to `.beads/issues.jsonl` and staged; bead IDs written
into each CUJ's `**Beads:**` line in `cuj.md`. No CUJ was skipped:
none carried a `Blocked:` line, and all three `Beads:` lines were
empty when the breakdown ran.

Work order: `0eq` first (P0, and `yyq` waits on it), `xt5` whenever,
`yyq` last. Tests first, red, then implementation, then green — per
bead, full suite after each.

## Baseline verification (before any code changes)

The plan's verification pins a read-only dump of `budget.db` before
and after the change, diffed. Method: the original is never opened by
any script here — it is copied (the `-wal` sidecar is 0 bytes, so the
copy is faithful) and the COPY is dumped, every row of every table in
id order, by `repl/04-budget-db-untouched.lisp`. The dump itself is
kept in `/tmp/opencode/payday-verify/` and NOT committed: it carries
the user's PBKDF2 hash. The script is committed; the checksum is not
secret and goes here.

Baseline, 2026-12-24, before a single line of fix code:

- `budget.db` sha256: `57fcaedf237dec4c04ede7462be97b81adaef03a8eef20c7b1471f1012859ed2`
- Dump agrees with the postmortem to the row: 1 user (foo), 15
  envelopes summing to exactly 706492¢ (hand-added: 129260+126000+
  20192+271777+30801+40000+8000+10528+9000+40000+525+12794+5716+
  1899+0), 1 income source (work, 427960¢, biweekly), 2 paydays both
  2026-12-23, 8 transactions (4 credits per press: 129260/126000/
  20192/152508).

## Final verification (2026-12-24)

- Suite: 520 checks, 0 failures, `sbcl --load run-tests.lisp`.
- CUJ-01 landed `03acdb8`, closing `0eq` and `yyq`: the conversion at
  the call site via `rescale-amount`, the postmortem scenario as the
  regression headstone, history pinned intact. Probe 1 re-run after
  the fix prints the converted numbers on the live process:
  60321/58800/9423/126829/74323 + Surplus 98264, Σ = the paycheck.
- CUJ-02 landed `183015e`, closing `xt5`: `paycheck-demand` answers
  per paycheck in that paycheck's units (329696 pinned), the income
  card shows demand beside the paycheck and flags over-subscription
  with the overage ($800.00 pinned). Zero JS, GET untouched.
- CUJ-03's test was written red-first inside the `0eq` session — five
  failing checks witnessed against the unfixed code — per the bead
  dependency. The fix turns it green; the era rows survive
  byte-identical.
- `budget.db`: after-dump byte-identical to before-dump (44 lines
  each, empty diff), and the original's sha256 is still
  `57fcaedf237dec4c04ede7462be97b81adaef03a8eef20c7b1471f1012859ed2`.
  The original was never opened by any script — copied, and the copy
  dumped. The fix changes the next press, not the ledger's memory.
- The scar, recorded so nobody re-meets it: a plain `let` binds
  simultaneously. The overage binding `(max 0 (- demand-cents amount))`
  referenced its sibling `amount`, compiled to a free global, and the
  compiler's "undefined variable: AMOUNT" was right all along —
  `let*` was the fix. The detour cost a dozen probes chasing homoglyphs,
  stale fasls, and macrolets before a four-line minimal repro
  (`(let ((x 1) (y (+ x 1))) y)`) settled it in one run. When the
  compiler and your reading of the code disagree, write the minimal
  repro before you suspect the compiler.

All three beads closed; `bd list --status=open` is empty. The PR from
`payday-unit-fix` into `common-lisp` is the handoff.






