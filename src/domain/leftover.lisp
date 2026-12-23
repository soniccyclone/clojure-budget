(in-package :budget)

;;; =====================================================================
;;; leftover.lisp — the one query that replaced three triggers.
;;;
;;; Decision 3: the transactions table is the ledger and the ledger is
;;; the truth. Leftover is SUM(amount_cents) read live — no cache
;;; table, no triggers, no dirty flag. Decision 7: cumulative since
;;; budget creation; timeframes feed paycheck math and rescale only.
;;;
;;; The old schema carried budget_value plus three triggers to keep it
;;; in sync. A personal ledger of a few thousand rows aggregates in
;;; under a millisecond; EXPLAIN it if you don't believe me.
;;; =====================================================================

(defun leftover-cents (budget-id)
  "The envelope balance for BUDGET-ID: every transaction for that
budget, summed. Zero transactions is zero cents — COALESCE, not NULL.
This is the query that replaced budget_value and its three triggers."
  (with-db (d)
    (first (first (sqlite:execute-to-list
                   d "SELECT COALESCE(SUM(amount_cents), 0) FROM transactions WHERE budget_id = ?"
                   budget-id)))))

(defun all-leftovers (user-id &key include-deleted-p)
  "The funds page (p.7): one plist per budget with the pieces a
template needs — :id :name :amount-cents :timeframe :leftover-cents
:deleted-at. Budgets without transactions zero-fill (LEFT JOIN), and
deleted budgets are excluded unless asked: a deleted budget's
leftover is frozen at whatever the ledger says, and p.7 retains it —
:deleted-at lets the funds page say WHEN it ended."
  (with-db (d)
    (let ((sql (format nil
                 "SELECT b.id, b.name, b.amount_cents, b.timeframe, COALESCE(SUM(t.amount_cents), 0), b.deleted_at
                    FROM budgets b
                    LEFT JOIN transactions t ON t.budget_id = b.id
                   WHERE b.user_id = ? ~A
                   GROUP BY b.id
                   ORDER BY b.id"
                 (if include-deleted-p "" "AND b.deleted_at IS NULL"))))
      (map 'list
           (lambda (row)
             (list :id (first row)
                   :name (second row)
                   :amount-cents (third row)
                   :timeframe (fourth row)
                   :leftover-cents (fifth row)
                   :deleted-at (sixth row)))
           (sqlite:execute-to-list d sql user-id)))))
