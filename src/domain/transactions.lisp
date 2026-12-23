(in-package :budget)

;;; =====================================================================
;;; transactions.lisp — the ledger. Every row is a fact.
;;;
;;; Sign convention (schema.sql): expenses negative, credits positive,
;;; signed, always. The domain owns the flip: callers hand magnitudes
;;; to add-expense!/add-credit! and the stored row carries the sign.
;;; update-transaction! is the exception — it sets the stored value
;;; faithfully, because editing history means editing the fact itself.
;;;
;;; A soft-deleted budget (p.7) accepts no new rows: it ended on its
;;; deleted_at, and the ledger does not grow facts for finished
;;; envelopes.
;;; =====================================================================

(defparameter *transaction-columns*
  "id, budget_id, amount_cents, tx_date, description, automated, payday_id"
  "The transaction row shape, positional: (id budget amount tx-date
description automated payday-id).")

(defun active-budget-p (budget-id)
  "T when BUDGET-ID exists and has not been soft-deleted."
  (with-db (d)
    (let ((rows (sqlite:execute-to-list
                 d "SELECT deleted_at FROM budgets WHERE id = ?" budget-id)))
      (and rows (null (caar rows))))))

(defun add-expense! (budget-id amount-cents &key description tx-date)
  "Record money going out: the caller hands the magnitude, the ledger
stores it negative. Answers the new transaction id. NIL description
and tx-date mean \"defaults\": empty and today."
  (when (minusp amount-cents)
    (error "expense magnitude must not be negative (got ~D)" amount-cents))
  (unless (active-budget-p budget-id)
    (error "budget ~D does not exist or has ended" budget-id))
  (setf description (or description ""))
  (setf tx-date (or tx-date (today-iso)))
  (with-db (d)
    (sqlite:execute-non-query
     d "INSERT INTO transactions (budget_id, amount_cents, tx_date, description)
        VALUES (?, ?, ?, ?)"
     budget-id (- amount-cents) tx-date description)
    (first (first (sqlite:execute-to-list d "SELECT last_insert_rowid()")))))

(defun add-credit! (budget-id amount-cents &key description tx-date
                    automated payday-id)
  "Record money coming in, stored positive. The payday engine (step 5)
calls this with :automated t and the payday's id — Decision 6: a
payday is a row, and its allocations are auditable credits. Answers
the new transaction id. NIL description and tx-date mean defaults."
  (when (minusp amount-cents)
    (error "credit magnitude must not be negative (got ~D)" amount-cents))
  (unless (active-budget-p budget-id)
    (error "budget ~D does not exist or has ended" budget-id))
  (setf description (or description ""))
  (setf tx-date (or tx-date (today-iso)))
  (with-db (d)
    (sqlite:execute-non-query
     d "INSERT INTO transactions (budget_id, amount_cents, tx_date, description, automated, payday_id)
        VALUES (?, ?, ?, ?, ?, ?)"
     budget-id amount-cents tx-date description
     (if automated 1 0) payday-id)
    (first (first (sqlite:execute-to-list d "SELECT last_insert_rowid()")))))

(defun find-transaction (id)
  "The transaction row for ID, or NIL."
  (with-db (d)
    (first (sqlite:execute-to-list
            d (format nil "SELECT ~A FROM transactions WHERE id = ?"
                      *transaction-columns*)
            id))))

(defun list-transactions (budget-id &key limit)
  "A budget's transactions, newest first: tx_date DESC, then id DESC so
same-day rows come back in reverse insertion order. :LIMIT caps the
result from the top of that order."
  (with-db (d)
    (let ((sql (format nil "SELECT ~A FROM transactions WHERE budget_id = ?
                    ORDER BY tx_date DESC, id DESC~A"
                       *transaction-columns*
                       (if limit " LIMIT ?" ""))))
      (if limit
          (sqlite:execute-to-list d sql budget-id limit)
          (sqlite:execute-to-list d sql budget-id)))))

(defun update-transaction! (id &key budget-id amount-cents description tx-date)
  "Rewrite a transaction's editable fields — the p.6 edit form's four
inputs and nothing more. The amount is the STORED (signed) value:
editing history edits the fact itself, so the caller hands the sign.
Unspecified fields keep their current values. The automated/payday
provenance never changes here: a row stays marked as the payday that
wrote it."
  (with-db (d)
    (let ((rows (sqlite:execute-to-list
                 d "SELECT budget_id, amount_cents, tx_date, description
                    FROM transactions WHERE id = ?" id)))
      (unless rows
        (error "no transaction with id ~D" id))
      (destructuring-bind (budget amount date desc) (first rows)
        (sqlite:execute-non-query
         d "UPDATE transactions SET budget_id = ?, amount_cents = ?, tx_date = ?, description = ?
            WHERE id = ?"
         (or budget-id budget) (or amount-cents amount)
         (or tx-date date) (or description desc)
         id)))))

(defun delete-transaction! (id)
  "Remove a transaction row. The prototype's history page only offers
edit (p.6), but the plan says CRUD, and a mis-keyed row should be
removable. Hard delete: this is the ledger, and the row stops being
a fact."
  (with-db (d)
    (unless (sqlite:execute-to-list d "SELECT 1 FROM transactions WHERE id = ?" id)
      (error "no transaction with id ~D" id))
    (sqlite:execute-non-query d "DELETE FROM transactions WHERE id = ?" id)))

(defun find-user-transaction (id user-id)
  "The transaction row for ID if it hangs off one of USER-ID's budgets,
else NIL. The history routes never hand one user another's ledger:
the join IS the ownership check."
  (with-db (d)
    (first (sqlite:execute-to-list
            d "SELECT t.id, t.budget_id, t.amount_cents, t.tx_date, t.description, t.automated, t.payday_id
               FROM transactions t
               JOIN budgets b ON b.id = t.budget_id
              WHERE t.id = ? AND b.user_id = ?"
            id user-id))))

(defun list-user-transactions (user-id &key limit)
  "Every transaction across USER-ID's budgets, newest first — the
history page (p.5). Joins budgets so the table can name the envelope;
transactions of soft-deleted budgets are INCLUDED (history is sacred,
p.7). Rows are positional: (id budget-name amount tx-date description
automated)."
  (with-db (d)
    (let ((sql (format nil
                 "SELECT t.id, b.name, t.amount_cents, t.tx_date, t.description, t.automated
                    FROM transactions t
                    JOIN budgets b ON b.id = t.budget_id
                   WHERE b.user_id = ?
                   ORDER BY t.tx_date DESC, t.id DESC~A"
                 (if limit " LIMIT ?" ""))))
      (if limit
          (sqlite:execute-to-list d sql user-id limit)
          (sqlite:execute-to-list d sql user-id)))))
