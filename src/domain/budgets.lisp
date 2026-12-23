(in-package :budget)

;;; =====================================================================
;;; budgets.lisp — the envelope definitions, and the p.4 hidden feature.
;;;
;;; A budget is a name, a per-paycheck target in cents, and a
;;; timeframe. The timeframe feeds exactly two things: paycheck math
;;; (step 5) and rescale — the hidden feature from the prototype's
;;; budget page: "if there is already a value in the amount field,
;;; changing the timeframe will modify the value. That way I can
;;; easily plug in a yearly salary and convert to bi-weekly without
;;; any extra work."
;;;
;;; Rescaling preserves the spending RATE: the prototype's own example
;;; decides the direction. $52,000/year flipped to bi-weekly must land
;;; near $2,000 — amount × days(new)/days(old) gives $1,994.52;
;;; the reciprocal would give one million three hundred thousand.
;;; =====================================================================

(defparameter *budget-timeframe-days*
  '(("weekly" . 7) ("biweekly" . 14) ("monthly" . 30) ("yearly" . 365))
  "The convention rescale runs on. Month and year are conventional
lengths (30/365), not calendar-true — a planning aid, and the tests
pin it so the convention is documented behavior.")

(defun timeframe-days (timeframe)
  "The length of TIMEFRAME in days. Signals on anything the schema
would reject anyway — fail loudly here rather than silently at the
CHECK constraint three layers down."
  (let ((pair (assoc timeframe *budget-timeframe-days* :test #'string=)))
    (or (cdr pair)
        (error "unknown budget timeframe ~S" timeframe))))

(defun rescale-amount (amount-cents old-timeframe new-timeframe)
  "Rescale an amount across a timeframe change so the spending rate
survives: amount × days(new)/days(old), rounded half-up. Same
timeframe: unchanged. Pure money math — rescale-budget! is where it
touches the database."
  (let ((old-days (timeframe-days old-timeframe))
        (new-days (timeframe-days new-timeframe)))
    (floor (+ (/ (* amount-cents new-days) old-days) 1/2))))

(defun check-positive-amount (amount-cents what)
  "Budget targets and paycheck amounts are magnitudes. Zero is a
legitimate placeholder; negative is nonsense, and the rescale math
would round it asymmetrically anyway."
  (when (minusp amount-cents)
    (error "~A must not be negative (got ~D cents)" what amount-cents)))

(defparameter *budget-columns*
  "id, name, amount_cents, timeframe, default_description, deleted_at"
  "The budget row shape, positional: (id name amount timeframe
default-description deleted-at).")

(defun create-budget! (user-id name amount-cents timeframe &key default-description)
  "Insert a budget for USER-ID; answer the new row id. The schema's
CHECK constraint is the timeframe rule's source of truth — this
function does not duplicate the rule."
  (check-positive-amount amount-cents "budget amount")
  (with-db (d)
    (sqlite:execute-non-query
     d "INSERT INTO budgets (user_id, name, amount_cents, timeframe, default_description)
        VALUES (?, ?, ?, ?, ?)"
     user-id name amount-cents timeframe default-description)
    (first (first (sqlite:execute-to-list d "SELECT last_insert_rowid()")))))

(defun list-budgets (user-id &key include-deleted-p)
  "USER-ID's budgets, oldest first. Deleted budgets are hidden unless
asked for — p.7 retains them, but the working UI mostly does not want
them in its dropdowns."
  (with-db (d)
    (sqlite:execute-to-list
     d (format nil "SELECT ~A FROM budgets WHERE user_id = ? ~A ORDER BY id"
               *budget-columns*
               (if include-deleted-p "" "AND deleted_at IS NULL"))
     user-id)))

(defun find-budget (id)
  "The budget row for ID, or NIL."
  (with-db (d)
    (first (sqlite:execute-to-list
            d (format nil "SELECT ~A FROM budgets WHERE id = ?" *budget-columns*)
            id))))

(defun update-budget! (id name amount-cents timeframe &key default-description)
  "Rewrite a budget's editable fields. The row must exist; a silent
zero-row UPDATE is how tables grow ghosts."
  (check-positive-amount amount-cents "budget amount")
  (with-db (d)
    (unless (sqlite:execute-to-list d "SELECT 1 FROM budgets WHERE id = ?" id)
      (error "no budget with id ~D" id))
    (sqlite:execute-non-query
     d "UPDATE budgets SET name = ?, amount_cents = ?, timeframe = ?, default_description = ?
        WHERE id = ?"
     name amount-cents timeframe default-description id))
  (values))

(defun soft-delete-budget! (id)
  "End a budget as of today (p.7): deleted_at gets the local date,
the row and its transaction history stay put. Answers the deleted_at
stamp."
  (let ((stamp (today-iso)))
    (with-db (d)
      (unless (sqlite:execute-to-list d "SELECT 1 FROM budgets WHERE id = ?" id)
        (error "no budget with id ~D" id))
      (sqlite:execute-non-query
       d "UPDATE budgets SET deleted_at = ? WHERE id = ?" stamp id))
    stamp))

(defun rescale-budget! (id new-timeframe)
  "The hidden feature, at the database: change the budget's timeframe
and rescale its stored amount in place so the spending rate survives.
Transactions are untouched — they are facts, not opinions. Answers
the new amount. Rescaling twice may drift by a cent; the pure tests
pin exactly how much."
  (with-db (d)
    (let ((rows (sqlite:execute-to-list
                 d "SELECT amount_cents, timeframe FROM budgets WHERE id = ?" id)))
      (unless rows
        (error "no budget with id ~D" id))
      (destructuring-bind (amount old-timeframe) (first rows)
        (let ((new-amount (rescale-amount amount old-timeframe new-timeframe)))
          (sqlite:execute-non-query
           d "UPDATE budgets SET amount_cents = ?, timeframe = ? WHERE id = ?"
           new-amount new-timeframe id)
          new-amount)))))

;;; ---------------------------------------------------------------------
;;; The user↔budget circle, closed the SQLite way (schema.sql): the
;;; user row is created with NULL pointers, budgets come after, and
;;; the pointers are set with an UPDATE. No deferrable-FK cleverness.
;;; ---------------------------------------------------------------------

(defun set-default-budget! (user-id budget-id)
  "Point USER-ID's default budget at BUDGET-ID — the envelope the home
page and the expense form lead with (prototype p.2/p.5). Ownership is
checked: one user's budget is never another's default."
  (with-db (d)
    (unless (sqlite:execute-to-list
             d "SELECT 1 FROM budgets WHERE id = ? AND user_id = ?" budget-id user-id)
      (error "budget ~D does not belong to user ~D" budget-id user-id))
    (sqlite:execute-non-query
     d "UPDATE users SET default_budget_id = ? WHERE id = ?" budget-id user-id)))

(defun set-surplus-budget! (user-id budget-id)
  "Point USER-ID's surplus budget at BUDGET-ID — where paycheck residue
goes by construction (Decision 2), not by apology."
  (with-db (d)
    (unless (sqlite:execute-to-list
             d "SELECT 1 FROM budgets WHERE id = ? AND user_id = ?" budget-id user-id)
      (error "budget ~D does not belong to user ~D" budget-id user-id))
    (sqlite:execute-non-query
     d "UPDATE users SET surplus_budget_id = ? WHERE id = ?" budget-id user-id)))

(defun default-budget-id (user-id)
  "The user's default budget id, or NIL if unset."
  (with-db (d)
    (first (first (sqlite:execute-to-list
                   d "SELECT default_budget_id FROM users WHERE id = ?" user-id)))))

(defun surplus-budget-id (user-id)
  "The user's surplus budget id, or NIL if unset. Step 5's payday
engine sends residue here."
  (with-db (d)
    (first (first (sqlite:execute-to-list
                   d "SELECT surplus_budget_id FROM users WHERE id = ?" user-id)))))

(defun budget-belongs-to-user-p (budget-id user-id)
  "T when BUDGET-ID is one of USER-ID's budgets. The mutating routes
check ownership before they write: a silent zero-row UPDATE across
users is how tables grow ghosts."
  (with-db (d)
    (sqlite:execute-to-list
     d "SELECT 1 FROM budgets WHERE id = ? AND user_id = ?" budget-id user-id)))
