(in-package :budget)

;;; =====================================================================
;;; payday.lisp — the heart of the app, and the part with no excuses.
;;;
;;; Decision 6: a payday is a row. One paydays row per paycheck, plus
;;; N credit transactions flagged automated with a foreign key back to
;;; the payday. The ledger stays auditable: if you ever need to know
;;; why Fun Money has $83 you didn't expect, the answer is one query
;;; away.
;;;
;;; allocate-paycheck is pure — paycheck cents in, credit allocations
;;; out — so it gets tested exhaustively before anything touches a
;;; database. The allocation rule, settled by Decision 2 and the
;;; schema's "per-paycheck allocation target":
;;;
;;;   * budgets are filled sequentially, in creation order, each up to
;;;     its target and capped by whatever paycheck is left;
;;;   * the residue goes to the surplus budget — by construction, not
;;;     by apology;
;;;   * zero allocations are dropped (a budget that gets nothing this
;;;     paycheck gets no row);
;;;   * the surplus budget never participates in the fill — it exists
;;;     to catch residue, so its own target is ignored.
;;; =====================================================================

(defun allocate-paycheck (paycheck-cents allocations &key surplus-id)
  "Pure money math: PAYCHECK-CENTS in, a list of (budget-id . cents)
credit allocations out, in fill order with the surplus residue last.
ALLOCATIONS is a list of (budget-id . target-cents) pairs; targets
arrive in paycheck units — the caller converted them from each budget's
own timeframe, and this function never sees a timeframe; negative
targets count as zero. Zero allocations are dropped. SURPLUS-ID
receives the residue and is otherwise skipped — it is never
double-dipped. Over-subscribed paycheck: later budgets simply get
nothing this time, and there is no residue to give away."
  (when (minusp paycheck-cents)
    (error "paycheck must not be negative (got ~D cents)" paycheck-cents))
  (let ((remaining paycheck-cents)
        (fill '()))
    (dolist (pair allocations)
      (destructuring-bind (budget-id . target) pair
        (unless (and surplus-id (= budget-id surplus-id))
          (let ((alloc (min (max 0 target) remaining)))
            (when (plusp alloc)
              (push (cons budget-id alloc) fill))
            (decf remaining alloc)))))
    ;; residue is pushed before the nreverse so it lands LAST —
    ;; fill order first, surplus row trailing
    (when (and surplus-id (plusp remaining))
      (push (cons surplus-id remaining) fill))
    (nreverse fill)))

(defun create-payday! (user-id income-source-id payday-date note)
  "Write the payday row; answer its id. The caller validates the
source and the date — this function only writes the fact."
  (with-db (d)
    (sqlite:execute-non-query
     d "INSERT INTO paydays (user_id, income_source_id, payday_date, note) VALUES (?, ?, ?, ?)"
     user-id income-source-id payday-date note)
    (first (first (sqlite:execute-to-list d "SELECT last_insert_rowid()")))))

(defun process-payday (user-id income-source-id &key payday-date note)
  "Press the button: the paycheck lands in the envelopes, in ONE
transaction — the payday row plus its credit transactions, or nothing
at all. NIL PAYDAY-DATE means today (local). Reads happen inside the
transaction on purpose: BEGIN IMMEDIATE holds the write lock, so the
allocation sees exactly the state it is about to write, and a second
simultaneous Pay Day queues behind the first instead of double-paying
from a stale read.

Refusals, loudly: an income source that isn't the user's, a payday
date that isn't ISO-shaped, and a missing or dead surplus budget —
residue has somewhere to go by construction, and a payday that might
lose it is a broken payday."
  (unless payday-date
    (setf payday-date (today-iso)))
  (unless (iso-date-p payday-date)
    (error "payday date must be YYYY-MM-DD (got ~S)" payday-date))
  (with-db-transaction ()
    (with-db (d)
      ;; The source must exist AND belong to the user; its name,
      ;; amount, and — the column this path used to ignore — its
      ;; timeframe come in the same breath. The name becomes the
      ;; credit description, the amount is the paycheck, the timeframe
      ;; is the unit every target gets converted into.
      (let ((rows (sqlite:execute-to-list
                   d "SELECT name, amount_cents, timeframe FROM income_sources
                       WHERE id = ? AND user_id = ?"
                   income-source-id user-id)))
        (unless rows
          (error "income source ~D does not belong to user ~D"
                 income-source-id user-id))
        (destructuring-bind (source-name paycheck-cents paycheck-timeframe) (first rows)
          ;; Surplus: must exist, be active, and be the user's own.
          (let ((surplus-id (surplus-budget-id user-id)))
            (unless (and surplus-id
                         (sqlite:execute-to-list
                          d "SELECT 1 FROM budgets WHERE id = ? AND user_id = ? AND deleted_at IS NULL"
                          surplus-id user-id))
              (error "no active surplus budget set for user ~D — payday residue has nowhere to go"
                     user-id))
            ;; Fill list: every active budget in creation order; the
            ;; surplus row rides along and allocate-paycheck skips it.
            ;;
            ;; The paycheck arrives in its own units and the envelopes
            ;; in theirs — convert every target from its own timeframe
            ;; into paycheck units HERE, the one place the fill list is
            ;; built, so allocate-paycheck never has to know a
            ;; timeframe exists. "rescale" reads odd inside payday, but
            ;; it is the app's one rate-preserving conversion (amount ×
            ;; days(new)/days(old), half-up) — the same rule the
            ;; rescale button runs, and one source of truth per rule.
            ;; Rounding drift of a cent or two is accepted (plan
            ;; decision 3) and Surplus absorbs it.
            (let ((allocations
                   (allocate-paycheck
                    paycheck-cents
                    (map 'list
                         (lambda (row)
                           (cons (first row)
                                 (rescale-amount (third row) (fourth row)
                                                paycheck-timeframe)))
                         (list-budgets user-id))
                    :surplus-id surplus-id)))
              (let ((payday-id (create-payday! user-id income-source-id
                                               payday-date note)))
                (dolist (pair allocations)
                  (add-credit! (car pair) (cdr pair)
                               :description source-name
                               :tx-date payday-date
                               :automated t
                               :payday-id payday-id))
                payday-id))))))))

(defun paycheck-demand (user-id)
  "What the envelopes ask of each paycheck, in that paycheck's units:
the sum of USER-ID's ACTIVE budget targets, each converted from its
own timeframe into the paycheck's with the same rescale-amount
conversion Pay Day runs at its call site — so the page and the press
agree to the cent. The surplus envelope is excluded: its target is
ignored at allocation, and counting it would tell a lie about what the
press will do. Answers a list of (income-source-id . demand-cents)
pairs, oldest source first. Zero envelopes asking zero is the truth,
not a special case."
  (let* ((counted (list-budgets user-id))
         (surplus-id (surplus-budget-id user-id)))
    (when surplus-id
      (setf counted (remove surplus-id counted :key #'first)))
    (map 'list
         (lambda (source)
           (destructuring-bind (id name amount timeframe) source
             (declare (ignore name amount))
             (cons id (reduce #'+ counted
                              :key (lambda (budget)
                                     (rescale-amount (third budget)
                                                     (fourth budget)
                                                     timeframe))
                              :initial-value 0))))
         (list-income-sources user-id))))
