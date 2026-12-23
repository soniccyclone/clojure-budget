(in-package :budget)

;;; =====================================================================
;;; payday.lisp — p.3: "Make sure this page is very pretty and fun for
;;; maximum user dopamine." This is a spec for a reward screen, and
;;; the plan says take the assignment seriously. The CSS carries the
;;; gradient; the markup carries the form: a source dropdown, a date
;;; defaulting to today, an optional note, and one big button. The
;;; POST itself lives in web.lisp (step 5) and redirects home to the
;;; fresh leftovers.
;;;
;;; cl-who note: the cond below is evaluated as a sexp (who.lisp
;;; collects non-tag forms for side effects only), so EVERY branch is
;;; wrapped in (htm ...) — a bare (:form ...) branch would compile to
;;; a function call on the :form keyword.
;;; =====================================================================

(defun render-payday-content (user-id)
  (with-html-output-to-string (s)
    (let ((sources (list-income-sources user-id))
          (surplus-id (surplus-budget-id user-id)))
      (htm
       (:section :class "card payday"
                 (:h1 (str "Pay Day!!"))
                 (cond
                   ((null sources)
                    (htm
                     (:p (str "no income sources yet."))
                     (:p (:a :href "/budgets" (str "add one on the budget page"))
                         (str " — the paycheck dropdown needs something to pay from."))))
                   (t
                    (htm
                     (when (null surplus-id)
                       (htm
                        (:p :class "error"
                            (str "no surplus budget set — paycheck residue has nowhere to go by construction. set one on the budget page first."))))
                     (:form :method "post" :action "/payday"
                            (:label (str "income source")
                                     (:select :name "income-source-id"
                                              (dolist (row sources)
                                                ;; row = (id name amount timeframe)
                                                (htm
                                                 (:option :value (escape-string (format nil "~D" (first row)))
                                                          (str (format nil "~A: ~A (~A)"
                                                                       (second row)
                                                                       (format-dollars (third row))
                                                                       (fourth row))))))))
                            (:label (str "date")
                                     (:input :type "date" :name "payday-date"
                                             :value (today-iso)))
                            (:label (str "note (optional)")
                                     (:input :type "text" :name "note" :size 40))
                            (:p (:button :type "submit" (str "Pay Day!!"))))))))))))

(defun render-payday-page (user-id &key user-name)
  (render-page "pay day"
               (render-payday-content user-id)
               :active :payday
               :user-name user-name))
