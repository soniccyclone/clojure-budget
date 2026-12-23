(in-package :budget)

;;; =====================================================================
;;; history.lisp — p.5: every transaction, editable going back as far
;;; as you want. The table renders straight off list-user-transactions
;;; (newest first, soft-deleted budgets included — history is sacred).
;;; The edit control is a real <a href="/history/42/edit"> that loads
;;; a full-page pre-filled form, per the plan. Deletion lives on the
;;; edit page — a deliberate second click, the zero-JS way of saying
;;; "are you sure" without a JavaScript confirm().
;;; =====================================================================

(defun render-history-content (user-id)
  (with-html-output-to-string (s)
    (let ((rows (list-user-transactions user-id)))
      ;; row = (id budget-name amount tx-date description automated)
      (htm
       (:h1 (str "history"))
       (if (null rows)
           (htm (:p (str "no transactions yet — the ledger is empty and honest.")))
           (htm
            (:table
             (:tr (:th (str "date"))
                  (:th (str "budget"))
                  (:th :class "amount" (str "amount"))
                  (:th (str "description"))
                  (:th (str "")))
             (dolist (row rows)
               (htm
                (:tr
                 (:td (str (fourth row)))
                 (:td (str (second row)))
                 (:td :class (if (minusp (third row)) "amount negative" "amount positive")
                      (str (format-dollars (third row))))
                 (:td (str (or (fifth row) ""))
                      ;; Decision 6: a payday is a row, and its
                      ;; allocations are auditable — the tag says so.
                      (when (plusp (or (sixth row) 0))
                        (htm " " (:span :class "tag" (str "payday")))))
                 (:td :class "actions"
                      (:a :href (format nil "/history/~D/edit" (first row))
                          (str "edit")))))))))))))

(defun render-history-page (user-id &key error-code user-name)
  (render-page "history"
               (render-history-content user-id)
               :error-code error-code
               :active :history
               :user-name user-name))