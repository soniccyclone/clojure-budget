(in-package :budget)

;;; =====================================================================
;;; home.lisp — p.1: the default budget's leftover, front and center.
;;;
;;; Note what's NOT here: no automation, no guessing at paydays. The
;;; user presses the button themselves — the prototype says the
;;; dopamine hit is the feature, and the plan agrees. The chart slot
;;; is where step 7's server-side SVG lands.
;;; =====================================================================

(defun render-home-content (user-id default-id)
  "The home fragment: the leftover headline (the default budget's
name is the most important link, p.1), the two big buttons, and the
chart slot."
  (with-html-output-to-string (s)
    (let ((budget (when default-id (find-budget default-id)))
          (leftover (when default-id (leftover-cents default-id))))
      (cond
        (budget
         (htm
          (:h1 (str "budget"))
          (:section :class "card"
                    (:p :class "leftover"
                        (:a :href "/funds" (str (second budget)))
                        " "
                        (:span :class (if (minusp leftover) "amount negative" "amount positive")
                               (str (format-dollars leftover))))
                    (:p :class "hint"
                        (str "leftover in your default budget — summed live from the ledger, no cache in sight")))
          (:p
           (:a :class "button" :href "/expense" (str "Enter Expense"))
           " "
           (:a :class "button" :href "/payday" (str "Pay Day!!")))
          ;; Step 7 renders the last-month spending chart here, as
          ;; inline SVG. The slot exists so the page already has its
          ;; shape; until then it is an empty section, not a promise.
          (:section :class "chart-slot" :id "home-chart"
                    (str "<!-- step 7: last-month spending line chart -->"))))
        (t
         (htm
          (:h1 (str "budget"))
          (:section :class "card"
                    (:p (str "no default budget set yet."))
                    (:p (:a :href "/budgets" (str "open the budget page"))
                        (str " to create envelopes and pick a default — the home page leads with it.")))))))))

(defun render-home-page (user-id &key error-code user-name)
  (render-page "budget"
               (render-home-content user-id (default-budget-id user-id))
               :error-code error-code
               :active :home
               :user-name user-name))