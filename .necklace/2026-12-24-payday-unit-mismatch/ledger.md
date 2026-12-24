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

