(in-package :budget)

;;; =====================================================================
;;; income.lisp — where the money comes from.
;;;
;;; Income sources carry the paycheck timeframe (weekly/biweekly/
;;; monthly — the schema's CHECK has no "yearly" on purpose: the
;;; paycheck math knows three frequencies). The paydays FK has no ON
;;; DELETE action: a source with payday history cannot be deleted, and
;;; that is deliberate — history retained, like budgets.
;;; =====================================================================

(defparameter *income-columns*
  "id, name, amount_cents, timeframe"
  "The income-source row shape, positional: (id name amount timeframe).")

(defparameter +income-timeframes+
  '("weekly" "biweekly" "monthly")
  "The paycheck frequencies the schema's income CHECK accepts — the
payday math knows three, not four. The dropdown renders from this;
the CHECK remains the source of truth.")

(defun create-income-source! (user-id name amount-cents timeframe)
  "Insert an income source; answer the new row id. The schema's CHECK
is the timeframe rule's source of truth — this function does not
duplicate the rule."
  (with-db (d)
    (sqlite:execute-non-query
     d "INSERT INTO income_sources (user_id, name, amount_cents, timeframe)
        VALUES (?, ?, ?, ?)"
     user-id name amount-cents timeframe)
    (first (first (sqlite:execute-to-list d "SELECT last_insert_rowid()")))))

(defun list-income-sources (user-id)
  "USER-ID's income sources, oldest first — the paycheck dropdown's
data (prototype p.3)."
  (with-db (d)
    (sqlite:execute-to-list
     d (format nil "SELECT ~A FROM income_sources WHERE user_id = ? ORDER BY id"
               *income-columns*)
     user-id)))

(defun find-income-source (id)
  "The income-source row for ID, or NIL."
  (with-db (d)
    (first (sqlite:execute-to-list
            d (format nil "SELECT ~A FROM income_sources WHERE id = ?"
                      *income-columns*)
            id))))

(defun update-income-source! (id name amount-cents timeframe)
  "Rewrite an income source's editable fields. The row must exist."
  (with-db (d)
    (unless (sqlite:execute-to-list d "SELECT 1 FROM income_sources WHERE id = ?" id)
      (error "no income source with id ~D" id))
    (sqlite:execute-non-query
     d "UPDATE income_sources SET name = ?, amount_cents = ?, timeframe = ? WHERE id = ?"
     name amount-cents timeframe id))
  (values))

(defun delete-income-source! (id)
  "Delete an income source with no payday history. A source that has
paid anything is undeletable — the FK error is the feature: the
paydays point at it, and the ledger keeps pointing at history."
  (with-db (d)
    (unless (sqlite:execute-to-list d "SELECT 1 FROM income_sources WHERE id = ?" id)
      (error "no income source with id ~D" id))
    (sqlite:execute-non-query d "DELETE FROM income_sources WHERE id = ?" id)))

(defun income-source-belongs-to-user-p (id user-id)
  "T when ID is one of USER-ID's income sources. Same reason as
budget-belongs-to-user-p: the mutating routes check before they write."
  (with-db (d)
    (sqlite:execute-to-list
     d "SELECT 1 FROM income_sources WHERE id = ? AND user_id = ?" id user-id)))
