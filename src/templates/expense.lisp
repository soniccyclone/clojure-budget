(in-package :budget)

;;; =====================================================================
;;; expense.lisp — p.2's form, and p.6's pre-filled reuse of it.
;;;
;;; "This UI will be the same as the transaction entry UI. Just with
;;; values already filled in from an actual expense entry." — the
;;; prototype says it outright, so one form function serves both:
;;; entry pre-fills $0.00 / default budget / today, edit pre-fills
;;; the row's own facts. The amount on edit is the STORED signed
;;; value — editing history edits the fact itself.
;;; =====================================================================

(defun render-expense-form (action budgets selected-id amount-str date-str desc-str label &key warning)
  "The expense form. BUDGETS is a list of (id . label) pairs — the
caller decides what each label says (an ended budget gets marked, on
the edit page). ATTRIBUTE values here are pure string forms: cl-who
princ's them into the tag, and a str/esc side effect would write to
the stream at the wrong position."
  (with-html-output-to-string (s)
    (when warning
      (htm (:p :class "error" (str warning))))
    (:form :method "post" :action action
           (:label (str "budget")
                    (:select :name "budget-id"
                             (dolist (pair budgets)
                               (htm
                                (:option :value (escape-string (format nil "~D" (car pair)))
                                         :selected (when (eql (car pair) selected-id) "selected")
                                         (str (cdr pair)))))))
           " "
           (:label (str "amount")
                    (:input :type "text" :name "amount" :value amount-str :size 10))
           " "
           (:label (str "date")
                    (:input :type "date" :name "date" :value date-str))
           " "
           (:label (str "description")
                    (:input :type "text" :name "description" :value desc-str :size 40))
           (:p (:button :type "submit" (str label))))))

(defun budget-pairs (user-id)
  "The user's active budgets as (id . name) pairs — the dropdown's
data, oldest first (list-budgets' order)."
  (map 'list (lambda (row) (cons (first row) (second row)))
       (list-budgets user-id)))

(defun render-expense-page (user-id &key error-code user-name)
  "The enter-transaction page, p.2's defaults exactly: amount
pre-filled with $0.00 (\"this textbox is always filled in with zero
dollars to start\"), the budget dropdown pre-filled with the default
budget, an HTML5 date defaulting to today, and a description field.
Fastest possible path from \"I bought something\" to it being
recorded."
  (render-page "enter expense"
               (with-html-output-to-string (s)
                 (:h1 (str "enter transaction"))
                 (str (render-expense-form "/expense"
                                           (budget-pairs user-id)
                                           (default-budget-id user-id)
                                           "$0.00"
                                           (today-iso)
                                           ""
                                           "record it")))
               :error-code error-code
               :active :expense
               :user-name user-name))

(defun render-edit-page (user-id tx-id row &key error-code user-name)
  "The edit page (p.6): the same form, pre-filled from ROW —
(id budget-id amount tx-date description automated payday-id). The
amount is the stored signed cents rendered as dollars; a tampered or
blank date falls back to the row's own. An automated row (written by
a payday) gets the p.9 warning before the user rewrites history."
  (let* ((current-budget-id (second row))
         (pairs (budget-pairs user-id))
         (in-list (find current-budget-id pairs :key #'car))
         (budget-row (find-budget current-budget-id))
         (amount (third row))
         (automated (sixth row)))
    (render-page "edit transaction"
                 (with-html-output-to-string (s)
                   (:h1 (str "edit transaction"))
                   (str (render-expense-form
                         (format nil "/history/~D/edit" tx-id)
                         ;; The row's own budget stays offered even
                         ;; when it has ended — history is sacred.
                         (if in-list
                             pairs
                             (append pairs
                                     (list (cons current-budget-id
                                                 (format nil "~A (ended)"
                                                         (or (second budget-row) "?"))))))
                         current-budget-id
                         (format-dollars amount)
                         (fourth row)
                         (or (fifth row) "")
                         "save edits"
                         :warning (when (plusp (or automated 0))
                                    "this row was written by a payday — editing it changes the record of what the paycheck did (p.9)")))
                   ;; Deleting a row is a second, separate form — the
                   ;; zero-JS way of saying "are you sure".
                   (:form :method "post"
                          :action (format nil "/history/~D/delete" tx-id)
                          (:p (:button :type "submit" :class "danger"
                                       (str "delete this row")))
                          (:p :class "hint"
                              (str "deleting removes the row from the ledger entirely. the rest of history stays."))))
                 :error-code error-code
                 :active :history
                 :user-name user-name)))