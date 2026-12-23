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
        ;; soft-delete: excluded by default, retained on request
        (budget::soft-delete-budget! gas)
        (is (= 1 (length (budget::all-leftovers user))))
        (let ((rows (budget::all-leftovers user :include-deleted-p t)))
          (is (= 2 (length rows)))
          (is (equal "Gas" (getf (second rows) :name))))))))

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
