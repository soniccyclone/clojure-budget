(in-package :budget)

;;; =====================================================================
;;; funds.lisp — p.7: leftover per budget, deleted budgets retained.
;;;
;;; "Deleted budgets retained: they just end on the day they're
;;; deleted. History is sacred." The table comes off all-leftovers
;;; with :include-deleted-p t — a deleted budget's leftover is frozen
;;; at whatever the ledger says, and the status column says when it
;;; ended. The chart slots are where step 7's server-side SVG lands:
;;; spending-vs-target lines per budget, and a pie.
;;; =====================================================================

(defun render-funds-content (user-id)
  (with-html-output-to-string (s)
    (let ((rows (all-leftovers user-id :include-deleted-p t)))
      (htm
       (:h1 (str "funds"))
       (if (null rows)
           (htm
            (:p (str "no budgets yet."))
            (:p (:a :href "/budgets" (str "the budget page"))
                (str " is where envelopes are born.")))
           (htm
            (:table
             (:tr (:th (str "budget"))
                  (:th :class "amount" (str "target"))
                  (:th :class "amount" (str "leftover"))
                  (:th (str "status")))
             (dolist (row rows)
               ;; row = (:id :name :amount-cents :timeframe :leftover-cents :deleted-at)
               (let ((leftover (getf row :leftover-cents))
                     (ended (getf row :deleted-at)))
                 (htm
                  (:tr :class (when ended "ended")
                       (:td (str (getf row :name)))
                       (:td :class "amount"
                            (str (format-dollars (getf row :amount-cents))))
                       (:td :class (if (minusp leftover) "amount negative" "amount positive")
                            (str (format-dollars leftover)))
                       (:td (if ended
                                (htm (str "ended ") (esc ended))
                                (htm (str (getf row :timeframe))))))))))
            ;; Step 7 renders the per-budget spending-vs-target lines
            ;; and the pie chart here, as inline SVG.
            (:section :class "chart-slot" :id "funds-charts"
                      (str "<!-- step 7: per-budget spending-vs-target lines + pie chart -->"))))))))

(defun render-funds-page (user-id &key user-name)
  (render-page "funds"
               (render-funds-content user-id)
               :active :funds
               :user-name user-name))