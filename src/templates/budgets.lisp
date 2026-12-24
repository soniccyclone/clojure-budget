(in-package :budget)

;;; =====================================================================
;;; budgets.lisp — p.4: the budget plan. Envelopes and income sources,
;;; each a card with its own little forms, because zero JavaScript
;;; means every mutation is a form POST. The hidden feature lives
;;; here too: change a budget's timeframe and the amount rescales to
;;; keep the spending rate — "plug in a yearly salary, flip to
;;; bi-weekly, done."
;;; =====================================================================

(defun render-timeframe-options (timeframes selected)
  "The timeframe <select> options, as a STRING. TIMEFRAMES is a list
of strings; SELECTED gets the selected attribute. This function owns
its own output context — cl-who's htm/str are macrolets and do not
cross function boundaries — so the caller splices the answer with
(str ...)."
  (with-html-output-to-string (s)
    (dolist (tf timeframes)
      (htm
       (:option :value (escape-string tf)
                :selected (when (string= tf selected) "selected")
                (str tf))))))

(defun render-budget-card (row default-id surplus-id)
  "One envelope's card: the update form (name, amount, default
description), the rescale form (the hidden feature), and the
default/surplus/end buttons. ROW is the positional budget row:
(id name amount timeframe default-description deleted-at)."
  (let ((id (first row))
        (name (second row))
        (amount (third row))
        (timeframe (fourth row))
        (desc (fifth row)))
    (with-html-output-to-string (s)
      (:section :class "budget-card"
                (:h3 (str name)
                     (when (and default-id (= id default-id))
                       (htm " " (:span :class "tag" (str "default"))))
                     (when (and surplus-id (= id surplus-id))
                       (htm " " (:span :class "tag" (str "surplus")))))
                (:form :method "post"
                       :action (format nil "/budgets/~D/update" id)
                       (:label (str "name")
                                (:input :type "text" :name "name"
                                        :value name :size 20))
                       " "
                       (:label (str "amount")
                                (:input :type "text" :name "amount"
                                        :value (format-dollars amount)
                                        :size 10))
                       " "
                       (:label (str "default description")
                                (:input :type "text"
                                        :name "default-description"
                                        :value (or desc "") :size 24))
                       " "
                       (:button :type "submit" :class "small" (str "save")))
                (:form :method "post"
                       :action (format nil "/budgets/~D/rescale" id)
                       (:label (str "timeframe")
                                (:select :name "timeframe"
                                         (str (render-timeframe-options
                                          (map 'list #'car *budget-timeframe-days*)
                                          timeframe))))
                       " "
                       (:button :type "submit" :class "small"
                                (str "change timeframe (rescales amount)")))
                (:p :class "hint"
                    (str "changing the timeframe rescales the amount to keep the spending rate — plug in a yearly salary, flip to bi-weekly, done."))
                (:div :class "controls"
                      (:form :method "post"
                             :action (format nil "/budgets/~D/default" id)
                             (:button :type "submit" :class "small"
                                      (str "make default")))
                      " "
                      (:form :method "post"
                             :action (format nil "/budgets/~D/surplus" id)
                             (:button :type "submit" :class "small"
                                      (str "make surplus")))
                      " "
                      (:form :method "post"
                             :action (format nil "/budgets/~D/delete" id)
                             (:button :type "submit" :class "small danger"
                                      (str "end budget"))))))))

(defun render-income-card (row demand-cents)
  "One income source's card: what the envelopes ask of it, update and
delete. ROW is (id name amount timeframe); DEMAND-CENTS is what the
active envelopes ask for, converted to this paycheck's units by
paycheck-demand — the addition that should have existed from day one,
printed next to the amount it competes with. Over-subscription gets a
flag with the overage: the number that hid in the database, on the
page where you would have seen it."
  (let* ((id (first row))
         (name (second row))
         (amount (third row))
         (timeframe (fourth row))
         (overage (max 0 (- demand-cents amount))))
    (with-html-output-to-string (s)
      (:section :class "budget-card"
                (:h3 (str name))
                (:p :class "hint"
                    (str (format nil "your envelopes ask for ~A per paycheck; your paycheck is ~A."
                                 (format-dollars demand-cents)
                                 (format-dollars amount)))
                    (when (plusp overage)
                      (htm " " (:span :class "tag"
                                      (str (format nil "Over-subscribed by ~A"
                                                   (format-dollars overage)))))))
                (:form :method "post"
                       :action (format nil "/income/~D/update" id)
                       (:label (str "name")
                                (:input :type "text" :name "name"
                                        :value name :size 20))
                       " "
                       (:label (str "amount")
                                (:input :type "text" :name "amount"
                                        :value (format-dollars amount)
                                        :size 10))
                       " "
                       (:label (str "timeframe")
                                (:select :name "timeframe"
                                         (str (render-timeframe-options
                                          +income-timeframes+ timeframe))))
                       " "
                       (:button :type "submit" :class "small" (str "save")))
                (:div :class "controls"
                      (:form :method "post"
                             :action (format nil "/income/~D/delete" id)
                             (:button :type "submit" :class "small danger"
                                      (str "delete"))))
                (:p :class "hint"
                    (str "a source that has paid anything stays — the paydays point at it, and the ledger keeps pointing at history."))))))

(defun render-budgets-content (user-id)
  "The whole plan page: the active envelopes, the ended ones (retained,
read-only — p.7), the create form, and the income section."
  (with-html-output-to-string (s)
    (let* ((all (list-budgets user-id :include-deleted-p t))
           (active (remove-if (lambda (row) (sixth row)) all))
           (ended (remove-if (lambda (row) (null (sixth row))) all))
           (default-id (default-budget-id user-id))
           (surplus-id (surplus-budget-id user-id))
           (income (list-income-sources user-id))
           (demands (paycheck-demand user-id)))
      (htm
       (:h1 (str "budget"))
       (:h2 (str "envelopes"))
       (:p :class "hint"
           (str "each envelope gets its target on every payday; whatever is left over lands in the surplus budget by construction."))
       (dolist (row active)
         (str (render-budget-card row default-id surplus-id)))
       (when ended
         (htm
          (:h2 (str "ended envelopes"))
          (:p :class "hint"
              (str "deleted budgets are retained: they ended on their deleted date, and their history stays in the ledger (p.7)."))
          (:table
           (:tr (:th (str "budget"))
                (:th :class "amount" (str "target"))
                (:th (str "ended")))
           (dolist (row ended)
             (htm
              (:tr :class "ended"
                   (:td (str (second row)))
                   (:td :class "amount"
                        (str (format-dollars (third row))))
                   (:td (str (sixth row)))))))))
       (:section :class "card"
                 (:h2 (str "new envelope"))
                 (:form :method "post" :action "/budgets"
                        (:label (str "name")
                                 (:input :type "text" :name "name" :size 20))
                        " "
                        (:label (str "amount")
                                 (:input :type "text" :name "amount"
                                         :value "$0.00" :size 10))
                        " "
                        (:label (str "timeframe")
                                 (:select :name "timeframe"
                                          (str (render-timeframe-options
                                           (map 'list #'car *budget-timeframe-days*)
                                           "weekly"))))
                        " "
                        (:label (str "default description")
                                 (:input :type "text" :name "default-description"
                                         :size 24))
                        (:p (:button :type "submit" (str "create envelope")))))
       (:h2 (str "income"))
       (:p :class "hint"
           (str "where the money comes from. the paycheck math knows three frequencies — the schema's CHECK is the rule, not this dropdown."))
       (dolist (row income)
         (str (render-income-card row (cdr (assoc (first row) demands)))))
       (:section :class "card"
                 (:h2 (str "new income source"))
                 (:form :method "post" :action "/income"
                        (:label (str "name")
                                 (:input :type "text" :name "name" :size 20))
                        " "
                        (:label (str "amount")
                                 (:input :type "text" :name "amount"
                                         :value "$0.00" :size 10))
                        " "
                        (:label (str "timeframe")
                                 (:select :name "timeframe"
                                          (str (render-timeframe-options
                                           +income-timeframes+ "biweekly"))))
                        (:p (:button :type "submit" (str "add income source")))))))))

(defun render-budgets-page (user-id &key error-code user-name)
  (render-page "budget"
               (render-budgets-content user-id)
               :error-code error-code
               :active :budget
               :user-name user-name))