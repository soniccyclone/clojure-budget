(in-package :budget.test)

(in-suite :budget)

;;; =====================================================================
;;; Step 4 of the plan: the domain layer. Money math gets tested like
;;; money math deserves — the rescale formula pinned to the cent (and
;;; to its own one-cent drift), the sign convention pinned, the leftover
;;; SUM pinned, soft-delete history retention pinned. These tests ran
;;; before the wires existed; step 5/6 wires them into routes.
;;; =====================================================================

(defun fresh-test-user (&optional (name "tester"))
  "A user row for domain tests. create-user! hashes with the harness's
low iteration count — fast enough per test."
  (budget::create-user! name "hunter2"))

;;; ---------------------------------------------------------------------
;;; Pure math: timeframes and rescale.
;;; ---------------------------------------------------------------------

(test timeframe-days-knows-the-convention
  "The day counts the rescale math runs on: 7/14/30/365. Month and
year are conventional lengths, not calendar-true — rescale is a
planning aid, and the tests pin the convention so it is documented
behavior."
  (is (= 7 (budget::timeframe-days "weekly")))
  (is (= 14 (budget::timeframe-days "biweekly")))
  (is (= 30 (budget::timeframe-days "monthly")))
  (is (= 365 (budget::timeframe-days "yearly")))
  (signals error (budget::timeframe-days "fortnight")))

(test rescale-preserves-the-spending-rate
  "The p.4 hidden feature: changing a budget's timeframe rescales the
amount so the RATE survives — the prototype's own example is plugging
in a yearly salary and converting to bi-weekly without any extra
work. $52,000/year × 14/365 ≈ $1,994.52 → half-up → 199452 cents."
  ;; weekly → biweekly doubles; biweekly → weekly halves
  (is (= 20000 (budget::rescale-amount 10000 "weekly" "biweekly")))
  (is (= 10000 (budget::rescale-amount 20000 "biweekly" "weekly")))
  ;; the salary case, exactly
  (is (= 199452 (budget::rescale-amount 5200000 "yearly" "biweekly")))
  ;; monthly ↔ yearly round-trips exactly (36500×30/365 = 3000)
  (is (= 36500 (budget::rescale-amount 3000 "monthly" "yearly")))
  (is (= 3000 (budget::rescale-amount 36500 "yearly" "monthly")))
  ;; same timeframe: untouched, even for awkward amounts
  (is (= 12345 (budget::rescale-amount 12345 "monthly" "monthly")))
  ;; zero stays zero
  (is (= 0 (budget::rescale-amount 0 "weekly" "yearly"))))

(test rescale-rounds-half-up
  "7 cents biweekly is exactly 182.5 cents yearly. Half-up says 183;
truncation or banker's rounding would say 182. Pinned."
  (is (= 183 (budget::rescale-amount 7 "biweekly" "yearly")))
  (is (= 548 (budget::rescale-amount 21 "biweekly" "yearly"))))

(test rescale-twice-drifts-by-a-cent-and-that-is-documented
  "The plan's Risks section: rescaling twice may surprise.
5,200,000 yearly → 199,452 biweekly → 5,199,999 yearly. One cent
gone, pinned so the surprise is documented behavior, not a bug
report three weeks from now."
  (let ((there (budget::rescale-amount 5200000 "yearly" "biweekly")))
    (is (= 199452 there))
    (is (= 5199999 (budget::rescale-amount there "biweekly" "yearly")))))

;;; ---------------------------------------------------------------------
;;; Budgets: CRUD, soft-delete, rescale at the database.
;;; ---------------------------------------------------------------------

(test budget-crud-roundtrips
  (with-test-db ()
    (let ((user (fresh-test-user)))
      (let ((id (budget::create-budget! user "Gas" 10000 "weekly"
                                        :default-description "Gas")))
        (is (integerp id))
        (let ((row (budget::find-budget id)))
          (is (= id (first row)))
          (is (equal "Gas" (second row)))
          (is (= 10000 (third row)))
          (is (equal "weekly" (fourth row)))
          (is (equal "Gas" (fifth row)))
          (is (null (sixth row))))
        ;; update rewrites the editable fields
        (budget::update-budget! id "Fuel" 12500 "biweekly" :default-description "Fuel")
        (let ((row (budget::find-budget id)))
          (is (equal "Fuel" (second row)))
          (is (= 12500 (third row)))
          (is (equal "biweekly" (fourth row)))
          (is (equal "Fuel" (fifth row))))
        ;; a negative target is nonsense; the domain refuses
        (signals error (budget::create-budget! user "Bad" -100 "weekly"))
        (signals error (budget::update-budget! id "Bad" -1 "weekly"))))))

(test budget-lists-are-per-user
  (with-test-db ()
    (let ((u1 (fresh-test-user "one"))
          (u2 (fresh-test-user "two")))
      (budget::create-budget! u1 "Theirs" 100 "weekly")
      (budget::create-budget! u2 "Mine" 200 "weekly")
      (is (= 1 (length (budget::list-budgets u1))))
      (is (equal "Theirs" (second (first (budget::list-budgets u1)))))
      (is (= 1 (length (budget::list-budgets u2))))
      (is (equal "Mine" (second (first (budget::list-budgets u2))))))))

(test soft-delete-retains-the-history
  "p.7: deleted budgets end here; history retained. The row goes
soft, the ledger keeps summing it, and no new transaction lands on a
budget that has ended."
  (with-test-db ()
    (let ((user (fresh-test-user)))
      (let ((id (budget::create-budget! user "Fun Money" 50000 "weekly")))
        (budget::add-credit! id 50000 :description "payday")
        (budget::add-expense! id 1279 :description "Taco Bell")
        (is (= 48721 (budget::leftover-cents id)))
        (budget::soft-delete-budget! id)
        ;; gone from the active list...
        (is (null (budget::list-budgets user)))
        ;; ...but still there when asked, with an ISO deleted_at
        (let ((rows (budget::list-budgets user :include-deleted-p t)))
          (is (= 1 (length rows)))
          (let ((deleted-at (sixth (first rows))))
            (is (= 10 (length deleted-at)))
            (is (char= #\- (char deleted-at 4)))
            (is (char= #\- (char deleted-at 7)))))
        ;; the ledger is untouched: leftover still sums history
        (is (= 48721 (budget::leftover-cents id)))
        ;; a dead budget accepts no new rows — it ended on its deleted_at
        (signals error (budget::add-expense! id 500 :description "posthumous"))))))

(test rescale-budget-mutates-in-place-and-leaves-facts-alone
  "The hidden feature at the database: the stored amount and timeframe
change; transactions are facts, not opinions, and stay exactly as
they were. The double-rescale drift is pinned at the pure level; this
pins the mutation."
  (with-test-db ()
    (let ((user (fresh-test-user)))
      (let ((id (budget::create-budget! user "Gas" 10000 "weekly")))
        (budget::add-expense! id 500 :description "gas")
        ;; 10000 weekly → 20000 biweekly, exactly ×2
        (is (= 20000 (budget::rescale-budget! id "biweekly")))
        (let ((row (budget::find-budget id)))
          (is (= 20000 (third row)))
          (is (equal "biweekly" (fourth row))))
        ;; the ledger did not move
        (is (= -500 (budget::leftover-cents id)))
        ;; rescaling to the same timeframe leaves the amount alone
        (is (= 20000 (budget::rescale-budget! id "biweekly")))
        (signals error (budget::rescale-budget! 999999 "weekly"))))))

(test default-and-surplus-budget-wiring
  "The schema's circular reference, closed the SQLite way: the user
row exists with NULL pointers, budgets come after, and the pointers
are set with an UPDATE. Ownership is checked — one user's budget is
never another's default."
  (with-test-db ()
    (let ((u1 (fresh-test-user "one"))
          (u2 (fresh-test-user "two")))
      (let ((b1 (budget::create-budget! u1 "Fun Money" 50000 "weekly"))
            (b2 (budget::create-budget! u1 "Gas" 10000 "weekly"))
            (b3 (budget::create-budget! u2 "Theirs" 100 "weekly")))
        (is (null (budget::default-budget-id u1)))
        (budget::set-default-budget! u1 b1)
        (budget::set-surplus-budget! u1 b2)
        (is (= b1 (budget::default-budget-id u1)))
        (is (= b2 (budget::surplus-budget-id u1)))
        ;; u2's budget is not u1's to assign
        (signals error (budget::set-default-budget! u1 b3))
        (signals error (budget::set-surplus-budget! u1 b3))
        ;; re-pointing is allowed — that's the whole UPDATE pattern
        (budget::set-default-budget! u1 b2)
        (is (= b2 (budget::default-budget-id u1)))))))

;;; ---------------------------------------------------------------------
;;; Transactions: the ledger, the sign convention, edit and delete.
;;; ---------------------------------------------------------------------

(test sign-convention-expenses-negative-credits-positive
  "The schema comment is the contract: expenses negative, credits
positive, signed, always. The domain owns the flip — callers hand
magnitudes; the stored row carries the sign."
  (with-test-db ()
    (let ((user (fresh-test-user)))
      (let ((id (budget::create-budget! user "Gas" 10000 "weekly")))
        (let ((tx (budget::add-expense! id 4999 :description "gas")))
          (is (integerp tx))
          (is (= -4999 (third (budget::find-transaction tx)))))
        (let ((tx (budget::add-credit! id 50000 :description "payday")))
          (is (= 50000 (third (budget::find-transaction tx)))))
        ;; a negative magnitude breaks the convention; the domain refuses
        (signals error (budget::add-expense! id -5))))))

(test transaction-update-and-delete
  (with-test-db ()
    (let ((user (fresh-test-user)))
      (let ((id (budget::create-budget! user "Fun Money" 10000 "weekly")))
        (let ((tx (budget::add-expense! id 1279 :description "Taco Bell"
                                        :tx-date "2026-07-01")))
          ;; the edit form (p.6) rewrites budget, amount, description,
          ;; date — and only those: the automated/payday provenance
          ;; never changes here.
          (budget::update-transaction! tx :budget-id id
                                       :amount-cents -2000
                                       :description "Morbius"
                                       :tx-date "2026-07-02")
          (let ((row (budget::find-transaction tx)))
            (is (= -2000 (third row)))
            (is (equal "Morbius" (fifth row)))
            (is (equal "2026-07-02" (fourth row)))
            (is (= 0 (sixth row)))
            (is (null (seventh row))))
          (signals error (budget::update-transaction! 999999 :amount-cents -1))
          (budget::delete-transaction! tx)
          (is (null (budget::find-transaction tx))))))))

(test transactions-list-newest-first
  (with-test-db ()
    (let ((user (fresh-test-user)))
      (let ((id (budget::create-budget! user "Gas" 10000 "weekly")))
        (budget::add-expense! id 100 :description "old" :tx-date "2026-07-01")
        (budget::add-expense! id 200 :description "middle" :tx-date "2026-07-02")
        (budget::add-expense! id 300 :description "same-day-1" :tx-date "2026-07-03")
        (budget::add-expense! id 400 :description "same-day-2" :tx-date "2026-07-03")
        ;; newest date first; within a day, newest insertion first
        (is (equal '("same-day-2" "same-day-1" "middle" "old")
                   (map 'list (lambda (row) (fifth row))
                        (budget::list-transactions id))))
        ;; :limit takes from the top of that order
        (let ((limited (budget::list-transactions id :limit 2)))
          (is (= 2 (length limited)))
          (is (equal "same-day-2" (fifth (first limited)))))))))

(test domain-functions-refuse-unknown-ids
  "Every writer checks the row exists before it writes. A silent
zero-row UPDATE is how ledgers grow ghosts."
  (with-test-db ()
    (signals error (budget::soft-delete-budget! 999999))
    (signals error (budget::rescale-budget! 999999 "weekly"))
    (signals error (budget::update-budget! 999999 "Ghost" 100 "weekly"))
    (signals error (budget::add-expense! 999999 100))
    (signals error (budget::add-credit! 999999 100))
    (signals error (budget::update-income-source! 999999 "Ghost" 100 "weekly"))
    (signals error (budget::delete-income-source! 999999))))

;;; ---------------------------------------------------------------------
;;; Income sources.
;;; ---------------------------------------------------------------------

(test income-source-crud
  (with-test-db ()
    (let ((user (fresh-test-user)))
      (let ((id (budget::create-income-source! user "Job" 200000 "biweekly")))
        (is (integerp id))
        (let ((rows (budget::list-income-sources user)))
          (is (= 1 (length rows)))
          (is (= id (first (first rows))))
          (is (equal "Job" (second (first rows))))
          (is (= 200000 (third (first rows))))
          (is (equal "biweekly" (fourth (first rows)))))
        (budget::update-income-source! id "Job" 210000 "weekly")
        (let ((row (budget::find-income-source id)))
          (is (= 210000 (third row)))
          (is (equal "weekly" (fourth row))))
        ;; no payday history: deletion is clean
        (budget::delete-income-source! id)
        (is (null (budget::find-income-source id)))))))

(test income-source-with-payday-history-is-undeletable
  "The paydays FK carries no ON DELETE action on purpose: a source
that has paid anything is undeletable, and the sqlite error is the
feature — history retained, like budgets."
  (with-test-db ()
    (let ((user (fresh-test-user)))
      (let ((id (budget::create-income-source! user "Job" 200000 "biweekly")))
        (budget::with-db (d)
          (sqlite:execute-non-query
           d "INSERT INTO paydays (user_id, income_source_id, payday_date) VALUES (?, ?, '2026-07-10')"
           user id))
        (signals sqlite:sqlite-error (budget::delete-income-source! id))
        (is (equal "Job" (second (budget::find-income-source id))))))))

;;; ---------------------------------------------------------------------
;;; Leftover: the SUM query that replaced three triggers.
;;; ---------------------------------------------------------------------

(test leftover-is-the-ledger-sum
  "Decision 3 and Decision 7 in one test: leftover is SUM(amount_cents)
read live off the transactions table — the ledger is the truth, and
it is cumulative since budget creation. No period rollover, no cache,
no reset. This is the query that replaced budget_value and its three
triggers in the old schema."
  (with-test-db ()
    (let ((user (fresh-test-user)))
      (let ((id (budget::create-budget! user "Fun Money" 50000 "weekly")))
        ;; no transactions: zero cents, not NULL
        (is (= 0 (budget::leftover-cents id)))
        (budget::add-credit! id 50000 :description "payday" :tx-date "2026-07-01")
        (budget::add-expense! id 1279 :description "Taco Bell" :tx-date "2026-07-01")
        (budget::add-expense! id 209 :description "Morbius" :tx-date "2026-07-02")
        (is (= 48512 (budget::leftover-cents id)))
        ;; a later date changes nothing about the mechanics —
        ;; everything since creation is one running total
        (budget::add-credit! id 10000 :description "payday" :tx-date "2026-07-15")
        (budget::add-expense! id 30000 :description "big one" :tx-date "2026-07-20")
        (is (= 28512 (budget::leftover-cents id)))))))

(test all-leftovers-joins-and-zero-fills
  "The funds page (p.7): one row per budget with the pieces a template
needs — name, target, timeframe, leftover. Budgets without
transactions zero-fill (LEFT JOIN), and deleted budgets are excluded
unless asked: a deleted budget's leftover is frozen at whatever the
ledger says, and p.7 retains it."
  (with-test-db ()
    (let ((user (fresh-test-user)))
      (let ((fun (budget::create-budget! user "Fun Money" 50000 "weekly"))
            (gas (budget::create-budget! user "Gas" 10000 "weekly")))
        (budget::add-credit! fun 50000)
        (budget::add-expense! fun 1279)
        (let ((rows (budget::all-leftovers user)))
          (is (= 2 (length rows)))
          (let ((first-row (first rows)))
            (is (equal "Fun Money" (getf first-row :name)))
            (is (= 50000 (getf first-row :amount-cents)))
            (is (equal "weekly" (getf first-row :timeframe)))
            (is (= 48721 (getf first-row :leftover-cents))))
          (let ((second-row (second rows)))
            (is (equal "Gas" (getf second-row :name)))
            (is (= 0 (getf second-row :leftover-cents)))))
        ;; soft-delete: excluded by default, retained on request —
        ;; and :deleted-at says when it ended (p.7)
        (budget::soft-delete-budget! gas)
        (is (= 1 (length (budget::all-leftovers user))))
        (let ((rows (budget::all-leftovers user :include-deleted-p t)))
          (is (= 2 (length rows)))
          (is (equal "Gas" (getf (second rows) :name)))
          (is (null (getf (first rows) :deleted-at)))
          (is-true (getf (second rows) :deleted-at)
                   "a soft-deleted budget's row carries its end date"))))))

;;; ---------------------------------------------------------------------
;;; Dates.
;;; ---------------------------------------------------------------------

(test today-iso-is-shape-correct
  "The ledger sorts on these strings, so they must be zero-padded
ISO-8601. Which actual today it is, the OS calendar knows; the shape
is the contract."
  (let ((s (budget::today-iso)))
    (is (= 10 (length s)))
    (is (every #'digit-char-p (subseq s 0 4)))
    (is (char= #\- (char s 4)))
    (is (char= #\- (char s 7)))
    (is (every #'digit-char-p (subseq s 5 7)))
    (is (every #'digit-char-p (subseq s 8 10)))))

;;; =====================================================================
;;; Step 5 of the plan: the payday engine. allocate-paycheck is pure —
;;; paycheck cents in, credit allocations out — so it gets tested
;;; exhaustively: empty budgets, zero targets, residue, one budget,
;;; over-subscribed paychecks, and the surplus rule (residue only,
;;; never double-dipped). Then process-payday against the real schema.
;;; =====================================================================

(test allocate-empty-budgets-sends-everything-to-surplus
  "No budgets yet: the whole paycheck is residue. This is the
by-construction rule — residue goes to surplus, not into the void."
  (is (equal '((9 . 200000))
             (budget::allocate-paycheck 200000 nil :surplus-id 9))))

(test allocate-without-surplus-drops-residue
  "The pure function does not force a surplus budget — that is
process-payday's job, which refuses to run without one. Documented
here so the two layers' contracts don't blur."
  (is (null (budget::allocate-paycheck 200000 nil))))

(test allocate-single-budget-under-paid
  "One budget, target below the paycheck: it gets its target, the
residue goes to surplus."
  (is (equal '((1 . 50000) (9 . 150000))
             (budget::allocate-paycheck 200000 '((1 . 50000)) :surplus-id 9))))

(test allocate-single-budget-exactly-paid
  "Target equals paycheck: exact fill, zero residue, and no surplus
row — zero allocations are dropped, the surplus row included."
  (is (equal '((1 . 200000))
             (budget::allocate-paycheck 200000 '((1 . 200000)) :surplus-id 9))))

(test allocate-single-budget-over-paid
  "Target above paycheck: the budget is capped at what exists. Over-
subscribed paychecks do not invent money."
  (is (equal '((1 . 200000))
             (budget::allocate-paycheck 200000 '((1 . 500000)) :surplus-id 9))))

(test allocate-fills-sequentially-in-order
  "Creation order decides who gets paid when the paycheck runs out:
first budget whole, second partial, third nothing. No residue left
to give away."
  (is (equal '((1 . 50000) (2 . 70000))
             (budget::allocate-paycheck 120000
                                        '((1 . 50000) (2 . 100000) (3 . 70000))
                                        :surplus-id 9))))

(test allocate-drops-zero-and-negative-targets
  "A zero target gets no row (nothing happened, nothing to audit). A
negative target counts as zero — it must not inflate the residue by
negative-allocation arithmetic."
  (is (equal '((2 . 100) (9 . 400))
             (budget::allocate-paycheck 500
                                        '((1 . 0) (2 . 100) (3 . 0) (4 . -999))
                                        :surplus-id 9))))

(test allocate-surplus-is-never-double-dipped
  "The surplus budget rides in the list (it IS a budget row) but its
target is ignored — it exists to catch residue, so it gets residue
only, and its row lands last."
  (is (equal '((1 . 50000) (2 . 10000) (9 . 140000))
             (budget::allocate-paycheck 200000
                                        '((1 . 50000) (9 . 30000) (2 . 10000))
                                        :surplus-id 9))))

(test allocate-zero-paycheck-allocates-nothing
  "A $0 paycheck produces no rows at all: every allocation is zero
and drops, residue is zero and drops. The payday row still exists —
a payday happened — but the ledger stays clean."
  (is (null (budget::allocate-paycheck 0 '((1 . 500)) :surplus-id 9))))

(test allocate-negative-paycheck-signals
  (signals error (budget::allocate-paycheck -1 nil :surplus-id 9)))

(test allocate-preserves-fill-order
  "Output order is fill order with the residue last — deterministic,
so the tests above can be written as equalities."
  (is (equal '((3 . 100) (1 . 200) (2 . 300))
             (budget::allocate-paycheck 10000
                                        '((3 . 100) (1 . 200) (2 . 300))))))

;;; ---------------------------------------------------------------------
;;; process-payday: the transaction that makes it real.
;;; ---------------------------------------------------------------------

(defun setup-payday-scenario (&key (paycheck 200000) (surplus-p t))
  "A user with a Job income source, three budgets (Fun Money 50000,
Gas 10000, Surplus 0), and — unless surplus-p is NIL — the surplus
pointer set. Answers (values user source fun gas surplus)."
  (let* ((user (fresh-test-user))
         (source (budget::create-income-source! user "Job" paycheck "biweekly"))
         (fun (budget::create-budget! user "Fun Money" 50000 "weekly"))
         (gas (budget::create-budget! user "Gas" 10000 "weekly"))
         (surplus (budget::create-budget! user "Surplus" 0 "weekly")))
    (when surplus-p
      (budget::set-surplus-budget! user surplus))
    (values user source fun gas surplus)))

(test process-payday-fills-the-envelopes
  "The whole flow in one test, under the unit conversion: the weekly
envelopes' targets convert into the biweekly paycheck's units (Fun
50000 -> 100000, Gas 10000 -> 20000), the paycheck lands in the
envelopes in creation order, the residue lands in surplus, and every
credit is an auditable row — automated, keyed to the payday, described
with the income source's name, dated the payday's date (Decision 6)."
  (with-test-db ()
    (multiple-value-bind (user source fun gas surplus)
        (setup-payday-scenario)
      (let ((payday-id (budget::process-payday user source
                                               :payday-date "2026-07-10"
                                               :note "summer")))
        (is (integerp payday-id))
        ;; envelopes: converted targets filled, residue to surplus
        (is (= 100000 (budget::leftover-cents fun)))
        (is (= 20000 (budget::leftover-cents gas)))
        (is (= 80000 (budget::leftover-cents surplus)))
        (budget::with-db (d)
          ;; the payday row: date, note, source
          (let ((row (first (sqlite:execute-to-list
                             d "SELECT payday_date, note, income_source_id
                                FROM paydays WHERE id = ?" payday-id))))
            (is (equal "2026-07-10" (first row)))
            (is (equal "summer" (second row)))
            (is (= source (third row))))
          ;; the credits: three of them, right amounts, right flags
          (let ((rows (sqlite:execute-to-list
                       d "SELECT amount_cents, description, automated, tx_date
                          FROM transactions WHERE payday_id = ? ORDER BY id"
                       payday-id)))
            (is (= 3 (length rows)))
            (is (equal '(100000 20000 80000) (mapcar #'first rows)))
            (is (every (lambda (row) (equal "Job" (second row))) rows))
            (is (every (lambda (row) (= 1 (third row))) rows))
            (is (every (lambda (row) (equal "2026-07-10" (fourth row))) rows))))))))

(test process-payday-defaults-the-date-to-today
  (with-test-db ()
    (multiple-value-bind (user source) (setup-payday-scenario)
      (let ((payday-id (budget::process-payday user source)))
        (budget::with-db (d)
          (let ((row (first (sqlite:execute-to-list
                             d "SELECT payday_date FROM paydays WHERE id = ?"
                             payday-id))))
            (is (equal (budget::today-iso) (first row)))))))))

(test process-payday-over-subscribed-pays-nothing-extra
  "Budgets whose converted targets total more than the paycheck: the
early budgets fill, the second takes the partial, the tail gets
nothing, and there is no residue — surplus stays untouched. Weekly
targets 70000 / 50000 / 10000 convert to 140000 / 100000 / 20000
against the same 200000-cent biweekly paycheck: 140000 fills whole,
the second is capped at the 60000 left, the third starves."
  (with-test-db ()
    (let ((user (fresh-test-user)))
      (let ((source (budget::create-income-source! user "Job" 200000 "biweekly"))
            (fun (budget::create-budget! user "Fun Money" 70000 "weekly"))
            (gas (budget::create-budget! user "Gas" 50000 "weekly"))
            (groceries (budget::create-budget! user "Groceries" 10000 "weekly"))
            (surplus (budget::create-budget! user "Surplus" 0 "weekly")))
        (budget::set-surplus-budget! user surplus)
        (budget::process-payday user source)
        (is (= 140000 (budget::leftover-cents fun)))
        (is (= 60000 (budget::leftover-cents gas)))
        (is (= 0 (budget::leftover-cents groceries)))
        (is (= 0 (budget::leftover-cents surplus)))))))

(test process-payday-twice-accumulates
  "Decision 7 again, at the payday level: two paydays are two sets
of credits, and leftover is the running total. No envelopes refill,
no resets — the ledger is the truth. Under the conversion each press
credits Fun its 100000-cent biweekly share; two presses, 200000."
  (with-test-db ()
    (multiple-value-bind (user source fun) (setup-payday-scenario)
      (budget::process-payday user source)
      (budget::process-payday user source)
      (is (= 200000 (budget::leftover-cents fun))))))

;;; ---------------------------------------------------------------------
;;; The unit conversion itself: the plan's pinned numbers are the
;;; contract, and every cent below was verified against the live
;;; rescale-amount by probe 2 of this change
;;; (.necklace/2026-12-24-payday-unit-mismatch/repl/). The postmortem's
;;; own scenario is the headstone and its proof
;;; (plans/2026-12-24-payday-math-postmortem.org).
;;; ---------------------------------------------------------------------

(test process-payday-converts-the-postmortem-scenario
  "The headstone and the proof: the database's own numbers, every
allocation hand-pinned, half-up. 706492 cents of monthly targets
against a 427960-cent biweekly paycheck is 329696 cents of converted
demand — everything fits, and Surplus catches the 98264-cent residue.
The raw numbers starved ten envelopes and punched Mortgage through its
own target; these are the cents that should have landed."
  (with-test-db ()
    (let ((user (fresh-test-user "postmortem")))
      (let ((source (budget::create-income-source! user "work" 427960 "biweekly"))
            (tithe (budget::create-budget! user "Tithe" 129260 "monthly"))
            (pm (budget::create-budget! user "Preston and Martina" 126000 "monthly"))
            (lsys (budget::create-budget! user "LightSys" 20192 "monthly"))
            (mort (budget::create-budget! user "Mortgage" 271777 "monthly"))
            (tail (budget::create-budget! user "Stafford-Youtube" 159263 "monthly"))
            (surplus (budget::create-budget! user "Surplus" 0 "monthly")))
        (budget::set-surplus-budget! user surplus)
        (budget::process-payday user source :payday-date "2026-12-24")
        (is (= 60321 (budget::leftover-cents tithe)))
        (is (= 58800 (budget::leftover-cents pm)))
        (is (= 9423 (budget::leftover-cents lsys)))
        (is (= 126829 (budget::leftover-cents mort)))
        (is (= 74323 (budget::leftover-cents tail)))
        (is (= 98264 (budget::leftover-cents surplus)))))))

(test process-payday-pins-the-rounding-drift
  "Three monthly envelopes of 100000 cents each convert to 46667
cents apiece — a sum of 140001 where the exact sum rounds to 140000.
A real cent of drift, accepted by decision 3 and pinned here: the
residue against a 200000-cent biweekly paycheck is 59999, and Surplus
absorbs it."
  (with-test-db ()
    (let ((user (fresh-test-user "drift")))
      (let ((source (budget::create-income-source! user "Job" 200000 "biweekly"))
            (a (budget::create-budget! user "A" 100000 "monthly"))
            (b (budget::create-budget! user "B" 100000 "monthly"))
            (c (budget::create-budget! user "C" 100000 "monthly"))
            (surplus (budget::create-budget! user "Surplus" 0 "monthly")))
        (budget::set-surplus-budget! user surplus)
        (budget::process-payday user source)
        (is (= 46667 (budget::leftover-cents a)))
        (is (= 46667 (budget::leftover-cents b)))
        (is (= 46667 (budget::leftover-cents c)))
        (is (= 59999 (budget::leftover-cents surplus)))))))

(test process-payday-converts-across-the-timeframe-grid
  "The conversion pinned at both extremes of the legal range instead
of only the pair the database happens to use: a yearly envelope
against a biweekly paycheck (x14/365), a biweekly envelope against a
monthly paycheck (x30/14). Same-timeframe conversion is the identity —
the rescale-amount docstring claims it, the rounding math delivers —
and gets one pinning test for free."
  (with-test-db ()
    ;; yearly envelope, biweekly paycheck: 36500 x 14/365 = 1400
    (let ((user (fresh-test-user "grid-yearly")))
      (let ((source (budget::create-income-source! user "Job" 200000 "biweekly"))
            (env (budget::create-budget! user "Rent" 36500 "yearly"))
            (surplus (budget::create-budget! user "Surplus" 0 "weekly")))
        (budget::set-surplus-budget! user surplus)
        (budget::process-payday user source)
        (is (= 1400 (budget::leftover-cents env)))))
    ;; biweekly envelope, monthly paycheck: 20000 x 30/14 = 42857
    (let ((user (fresh-test-user "grid-biweekly")))
      (let ((source (budget::create-income-source! user "Job" 100000 "monthly"))
            (env (budget::create-budget! user "Fun" 20000 "biweekly"))
            (surplus (budget::create-budget! user "Surplus" 0 "weekly")))
        (budget::set-surplus-budget! user surplus)
        (budget::process-payday user source)
        (is (= 42857 (budget::leftover-cents env)))))
    ;; monthly envelope, monthly paycheck: the identity, for free
    (let ((user (fresh-test-user "grid-identity")))
      (let ((source (budget::create-income-source! user "Job" 50000 "monthly"))
            (env (budget::create-budget! user "Same" 12345 "monthly"))
            (surplus (budget::create-budget! user "Surplus" 0 "weekly")))
        (budget::set-surplus-budget! user surplus)
        (budget::process-payday user source)
        (is (= 12345 (budget::leftover-cents env)))))))

;;; ---------------------------------------------------------------------
;;; Decision 4 at suite level: transactions are facts. The two
;;; wrong-unit presses of 2026-12-23 stay in the ledger — the fix
;;; changes the next press, not the ledger's memory. No future change
;;; may smuggle in a migration.
;;; ---------------------------------------------------------------------

(test process-payday-leaves-history-intact
  "Seed the era's rows by hand — the postmortem's five monthly
envelopes and Surplus, plus the wrong-unit press's payday row and its
four credits — then press again under the fix. The seeded rows survive
byte-identical: same amounts, same count. The new press writes its own
six transaction rows in paycheck units. Leftover is the live sum
across both eras, which is the ledger being the ledger."
  (with-test-db ()
    (let ((user (fresh-test-user "era")))
      (let ((source (budget::create-income-source! user "work" 427960 "biweekly"))
            (tithe (budget::create-budget! user "Tithe" 129260 "monthly"))
            (pm (budget::create-budget! user "Preston and Martina" 126000 "monthly"))
            (lsys (budget::create-budget! user "LightSys" 20192 "monthly"))
            (mort (budget::create-budget! user "Mortgage" 271777 "monthly"))
            (tail (budget::create-budget! user "Stafford-Youtube" 159263 "monthly"))
            (surplus (budget::create-budget! user "Surplus" 0 "monthly")))
        (budget::set-surplus-budget! user surplus)
        ;; the era's press, written as facts: a payday row and its
        ;; four credits, exactly as budget.db carries them
        (let ((era-payday (budget::create-payday! user source "2026-12-23" nil)))
          (budget::add-credit! tithe 129260 :description "work"
                               :tx-date "2026-12-23" :automated t :payday-id era-payday)
          (budget::add-credit! pm 126000 :description "work"
                               :tx-date "2026-12-23" :automated t :payday-id era-payday)
          (budget::add-credit! lsys 20192 :description "work"
                               :tx-date "2026-12-23" :automated t :payday-id era-payday)
          (budget::add-credit! mort 152508 :description "work"
                               :tx-date "2026-12-23" :automated t :payday-id era-payday)
          ;; the fixed press, inside the era's scope so the comparison
          ;; can name both paydays
          (let ((new-payday (budget::process-payday user source
                                                   :payday-date "2026-12-24")))
            (budget::with-db (d)
              ;; the era's rows: untouched, byte-identical
              (let ((era-rows (sqlite:execute-to-list
                               d "SELECT budget_id, amount_cents FROM transactions
                                  WHERE payday_id = ? ORDER BY id" era-payday)))
                (is (= 4 (length era-rows)))
                (is (equal '((1 . 129260) (2 . 126000) (3 . 20192) (4 . 152508))
                            (map 'list (lambda (row) (cons (first row) (second row)))
                                 era-rows))))
              ;; the new press: converted amounts, six rows
              (let ((new-rows (sqlite:execute-to-list
                               d "SELECT budget_id, amount_cents FROM transactions
                                  WHERE payday_id = ? ORDER BY id" new-payday)))
                (is (= 6 (length new-rows)))
                (is (equal '((1 . 60321) (2 . 58800) (3 . 9423)
                            (4 . 126829) (5 . 74323) (6 . 98264))
                            (map 'list (lambda (row) (cons (first row) (second row)))
                                 new-rows)))))))
        ;; leftover is the live sum across both eras — and the era's
        ;; press left no residue, so Surplus only ever caught the new
        ;; press's 98264
        (is (= (+ 129260 60321) (budget::leftover-cents tithe)))
        (is (= (+ 152508 126829) (budget::leftover-cents mort)))
        (is (= 98264 (budget::leftover-cents surplus)))))))

;;; ---------------------------------------------------------------------
;;; Item 2's domain helper: what the envelopes ask of each paycheck,
;;; in that paycheck's units. The addition that should have existed
;;; from day one.
;;; ---------------------------------------------------------------------

(test paycheck-demand-excludes-surplus-and-converts
  "The postmortem's monthly envelopes (sum 706492) convert to 329696
per biweekly paycheck — probe 2's number, live. The surplus envelope's
fat target is excluded (its target is ignored at allocation) and a
soft-deleted envelope's fat target is excluded (deleted envelopes are
not active): the answer tells the truth about what Pay Day will do,
not what the envelopes nominally ask."
  (with-test-db ()
    (let ((user (fresh-test-user "demand")))
      (let ((source (budget::create-income-source! user "work" 427960 "biweekly"))
            (surplus (budget::create-budget! user "Surplus" 999999 "monthly"))
            (ended (budget::create-budget! user "Ended" 888888 "monthly")))
        (budget::create-budget! user "Tithe" 129260 "monthly")
        (budget::create-budget! user "Preston and Martina" 126000 "monthly")
        (budget::create-budget! user "LightSys" 20192 "monthly")
        (budget::create-budget! user "Mortgage" 271777 "monthly")
        (budget::create-budget! user "Stafford-Youtube" 159263 "monthly")
        (budget::set-surplus-budget! user surplus)
        (budget::soft-delete-budget! ended)
        (is (= 329696 (cdr (assoc source (budget::paycheck-demand user)))))))))

(test process-payday-refuses-a-foreign-source
  "One user's paycheck source is not another's to press Pay Day with.
And the refusal leaves nothing behind — no payday row, no credits."
  (with-test-db ()
    (let ((u1 (fresh-test-user "one"))
          (u2 (fresh-test-user "two")))
      (let ((source (budget::create-income-source! u2 "Job" 200000 "biweekly")))
        ;; u1 has no budgets and no surplus — the source-ownership
        ;; check fires first, so that is all this needs
        (signals error (budget::process-payday u1 source))
        (budget::with-db (d)
          (is (= 0 (first (first (sqlite:execute-to-list
                                  d "SELECT count(*) FROM paydays")))))
          (is (= 0 (first (first (sqlite:execute-to-list
                                  d "SELECT count(*) FROM transactions"))))))))))

(test process-payday-refuses-without-a-surplus-budget
  "Residue has somewhere to go by construction. A user who never set
a surplus budget gets a refusal, not a silent loss — and again, the
refusal writes nothing."
  (with-test-db ()
    (multiple-value-bind (user source) (setup-payday-scenario :surplus-p nil)
      (signals error (budget::process-payday user source))
      (budget::with-db (d)
        (is (= 0 (first (first (sqlite:execute-to-list
                                d "SELECT count(*) FROM paydays")))))))))

(test process-payday-refuses-a-dead-surplus-budget
  "A soft-deleted surplus budget ended (p.7); residue pointing at it
would land on a finished envelope. Refusal."
  (with-test-db ()
    (multiple-value-bind (user source fun gas surplus)
        (setup-payday-scenario)
      (declare (ignore fun gas))
      (budget::soft-delete-budget! surplus)
      (signals error (budget::process-payday user source)))))

(test process-payday-refuses-a-garbage-date
  "The column stores TEXT and the ledger sorts on it; 'July 10th'
would poison the sort. The writer checks the shape."
  (with-test-db ()
    (multiple-value-bind (user source) (setup-payday-scenario)
      (signals error (budget::process-payday user source :payday-date "July 10th"))
      (signals error (budget::process-payday user source :payday-date "2026-7-10"))
      (signals error (budget::process-payday user source :payday-date "")))))

(test iso-date-p-knows-the-shape
  (is-true (budget::iso-date-p "2026-07-10"))
  (is-false (budget::iso-date-p "2026-7-10"))
  (is-false (budget::iso-date-p "2026-07-1O"))  ; letter O, not zero
  (is-false (budget::iso-date-p "20ab-10-10"))
  (is-false (budget::iso-date-p ""))
  (is-false (budget::iso-date-p nil)))

;;; =====================================================================
;;; Step 6 of the plan: the UI's domain support. The browser speaks
;;; dollars and the ledger speaks cents, so the translators get tested
;;; like the rest of the money math; the history queries get tested
;;; because the history page renders straight off them.
;;; =====================================================================

(test parse-dollars-round-trips-exactly
  "The amount field submits dollars; the ledger stores cents. The
translation is integer string arithmetic rounded half-up — the same
convention rescale uses — never the reader's float opinion."
  (is (= 0 (budget::parse-dollars-to-cents "0.00")))
  (is (= 1234 (budget::parse-dollars-to-cents "12.34")))
  (is (= 1200 (budget::parse-dollars-to-cents "12")))
  (is (= 1250 (budget::parse-dollars-to-cents "12.5")))
  (is (= 50 (budget::parse-dollars-to-cents ".5")))
  (is (= -1234 (budget::parse-dollars-to-cents "-12.34")))
  (is (= 1234 (budget::parse-dollars-to-cents "$12.34")))
  (is (= 123450 (budget::parse-dollars-to-cents "1,234.5")))
  (is (= 700 (budget::parse-dollars-to-cents "  7.00  ")))
  ;; half-up past the second decimal: 1.005 -> 101, 1.004 -> 100
  (is (= 101 (budget::parse-dollars-to-cents "1.005")))
  (is (= 100 (budget::parse-dollars-to-cents "1.004")))
  ;; round-trip: formatting then parsing gives back the cents
  (dolist (cents '(0 1 -1 99 100 101 1234 -1234 999999999))
    (is (= cents (budget::parse-dollars-to-cents (budget::format-dollars cents))))))

(test parse-dollars-refuses-garbage
  "A hand-crafted POST is not a form submission. Anything that is not
a dollar amount is a refusal, loudly — a silent zero in a ledger is
worse than an error page."
  (dolist (garbage '("" "   " "abc" "12abc" "$" "$$" "1.2.3" "12 34"
                     "NaN" "()" "#x1F" "1e3" "--5" "+"))
    (signals error (budget::parse-dollars-to-cents garbage))))

(test format-dollars-is-what-humans-read
  (is (equal "$12.34" (budget::format-dollars 1234)))
  (is (equal "-$12.34" (budget::format-dollars -1234)))
  (is (equal "$0.05" (budget::format-dollars 5)))
  (is (equal "$0.00" (budget::format-dollars 0)))
  (is (equal "$1.00" (budget::format-dollars 100)))
  (is (equal "-$0.05" (budget::format-dollars -5)))
  (is (equal "$12345.67" (budget::format-dollars 1234567))))

(test find-user-transaction-checks-ownership
  "The history edit routes never hand one user another's ledger: the
join IS the ownership check. A transaction that exists but belongs to
somebody else answers NIL, exactly like one that does not exist."
  (with-test-db ()
    (let* ((u1 (fresh-test-user "one"))
           (u2 (fresh-test-user "two"))
           (b1 (budget::create-budget! u1 "Mine" 10000 "weekly"))
           (b2 (budget::create-budget! u2 "Theirs" 10000 "weekly"))
           (tx1 (budget::add-expense! b1 500 :description "mine"))
           (tx2 (budget::add-expense! b2 600 :description "theirs"))
           (row (budget::find-user-transaction tx1 u1)))
      ;; own transaction: found, with the full row
      (is (= tx1 (first row)))
      (is (= b1 (second row)))
      (is (= -500 (third row)))
      ;; somebody else's: NIL, not the row
      (is (null (budget::find-user-transaction tx1 u2)))
      (is (null (budget::find-user-transaction tx2 u1)))
      ;; nonexistent: also NIL
      (is (null (budget::find-user-transaction 999999 u1))))))

(test list-user-transactions-is-the-history-page
  "Newest first across all of the user's budgets — and the transactions
of a soft-deleted budget are INCLUDED, because history is sacred
(p.7). Another user's rows never appear."
  (with-test-db ()
    (let* ((u1 (fresh-test-user "one"))
           (u2 (fresh-test-user "two"))
           (b1 (budget::create-budget! u1 "Fun Money" 10000 "weekly"))
           (b2 (budget::create-budget! u1 "Gas" 10000 "weekly"))
           (b3 (budget::create-budget! u2 "Theirs" 10000 "weekly")))
      (budget::add-expense! b1 100 :description "old" :tx-date "2026-07-01")
      (budget::add-expense! b2 200 :description "middle" :tx-date "2026-07-02")
      (budget::add-credit! b1 5000 :description "new" :tx-date "2026-07-03")
      (budget::add-expense! b3 999 :description "not-mine" :tx-date "2026-07-04")
      ;; newest first, across budgets, never the other user's
      (let ((rows (budget::list-user-transactions u1)))
        (is (= 3 (length rows)))
        (is (equal "new" (fifth (first rows))))
        (is (= 5000 (third (first rows))))
        (is (equal "Fun Money" (second (first rows))))
        (is (equal "middle" (fifth (second rows))))
        (is (equal "old" (fifth (third rows)))))
      ;; :limit takes from the top
      (is (= 2 (length (budget::list-user-transactions u1 :limit 2))))
      ;; soft-delete the budget: its history stays in the table
      (budget::soft-delete-budget! b1)
      (let ((rows (budget::list-user-transactions u1)))
        (is (= 3 (length rows)))
        (is (equal "new" (fifth (first rows))))))))

(test ownership-predicates-know-their-rows
  "The mutating routes gate on these: a budget or income source that
is not the user's is not theirs to rescale, update, or delete."
  (with-test-db ()
    (let* ((u1 (fresh-test-user "one"))
           (u2 (fresh-test-user "two"))
           (b1 (budget::create-budget! u1 "Mine" 10000 "weekly"))
           (b2 (budget::create-budget! u2 "Theirs" 10000 "weekly"))
           (i1 (budget::create-income-source! u1 "Job" 200000 "biweekly"))
           (i2 (budget::create-income-source! u2 "Other" 100000 "weekly")))
      (is-true (budget::budget-belongs-to-user-p b1 u1))
      (is-false (budget::budget-belongs-to-user-p b1 u2))
      (is-false (budget::budget-belongs-to-user-p b2 u1))
      (is-false (budget::budget-belongs-to-user-p 999999 u1))
      (is-true (budget::income-source-belongs-to-user-p i1 u1))
      (is-false (budget::income-source-belongs-to-user-p i1 u2))
      (is-false (budget::income-source-belongs-to-user-p i2 u1))
      (is-false (budget::income-source-belongs-to-user-p 999999 u1)))))

(test expense-and-credit-defaults-survive-nil
  "A route that passes :tx-date nil (blank form field) gets today's
date, not a NOT NULL violation: the defaults live inside the
functions, not in the keyword defaults a NIL can override."
  (with-test-db ()
    (let* ((user (fresh-test-user))
           (id (budget::create-budget! user "Gas" 10000 "weekly"))
           (tx-exp (budget::add-expense! id 500 :description nil :tx-date nil))
           (tx-cr (budget::add-credit! id 100 :description nil :tx-date nil))
           (row-exp (budget::find-transaction tx-exp))
           (row-cr (budget::find-transaction tx-cr)))
      (is (equal "" (fifth row-exp)))
      (is (= 10 (length (fourth row-exp)))
          "a NIL tx-date must become today's ISO date")
      (is (equal "" (fifth row-cr)))
      (is (= 10 (length (fourth row-cr)))))))
