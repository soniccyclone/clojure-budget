(in-package :budget.test)

(in-suite :budget)

;;; =====================================================================
;;; Step 6: the routes. Every mutation is a form POST answered with a
;;; 302 (Post/Redirect/Get) — these tests pin the redirect target and
;;; the database fact behind it. Refusals bounce to the page that can
;;; explain itself with an error code; the tests pin the code too.
;;; =====================================================================

(defun make-session (user-id user-name)
  "A session hash shaped like the one the login route stores."
  (let ((session (make-hash-table :test 'equal)))
    (setf (gethash "user-id" session) user-id
          (gethash "user-name" session) user-name)
    session))

(defun call-route (path &key (method :get) body-parameters query-parameters user-id user-name)
  "Call the app with a seeded session and flatten the result:
(status location body-string). The location is NIL for non-redirects."
  (let* ((session (when user-id (make-session user-id (or user-name "tester"))))
         (result (lack.component:call *app*
                   (test-env path :method method
                             :body-parameters body-parameters
                             :query-parameters query-parameters
                             :session session))))
    (list (first result)
          (getf (second result) :location)
          (budget::render-lack-body (third result)))))

;;; ---------------------------------------------------------------------
;;; Home (p.1).
;;; ---------------------------------------------------------------------

(test home-page-leads-with-the-default-budget-leftover
  "The default budget's leftover, front and center: its name is the
most important link (to /funds), and the leftover sums live off the
ledger. $100 in, $30 out → $70 leftover, shown as $70.00."
  (with-test-db ()
    (let ((user-id (fresh-test-user "homey")))
      (let ((budget-id (budget::create-budget! user-id "groceries" 10000 "monthly")))
        (budget::set-default-budget! user-id budget-id)
        ;; leftover is the live SUM of the ledger (Decision 3) — the
        ;; target amount is NOT a transaction. A payday credit of
        ;; $100 minus a $30 expense sums to $70.
        (budget::add-credit! budget-id 10000 :description "payday" :automated t)
        (budget::add-expense! budget-id 3000 :description "milk")
        (let ((result (call-route "/" :user-id user-id)))
          (is (= 200 (first result)))
          (let ((html (third result)))
            (is (search "groceries" html) "budget name is on the page")
            (is (search "$70.00" html) "leftover is summed live")
            (is (search "href='/funds'" html) "the name links to funds")
            (is (search "/expense" html) "Enter Expense button")
            (is (search "/payday" html) "Pay Day button")))))))

;;; ---------------------------------------------------------------------
;;; Enter expense (p.2).
;;; ---------------------------------------------------------------------

(test expense-page-prefills-zero-and-the-default-budget
  "The p.2 spec: amount pre-filled with $0.00, budget dropdown
pre-filled with the default, date defaulting to today, a description
field. Fastest path from 'I bought something' to recorded."
  (with-test-db ()
    (let ((user-id (fresh-test-user "spender")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly")))
        (budget::set-default-budget! user-id budget-id)
        (let ((result (call-route "/expense" :user-id user-id)))
          (is (= 200 (first result)))
          (let ((html (third result)))
            (is (search "$0.00" html) "amount textbox starts at zero")
            (is (search "food" html) "default budget is pre-selected in the dropdown")
            (is (search "selected" html) "the default's option carries selected")
            (is (search (budget::today-iso) html) "date defaults to today")
            (is (search "action='/expense'" html) "the form posts to itself")))))))

(test expense-post-records-the-row-and-redirects-to-history
  "PRG: the POST answers 302 to the page that shows the result —
history, where the new row is now a fact. $12.34 stores as 1234
cents, negative by convention."
  (with-test-db ()
    (let ((user-id (fresh-test-user "ledger")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly")))
        (let ((result (call-route "/expense" :method :post :user-id user-id
                                  :body-parameters
                                  `(("budget-id" . ,(format nil "~D" budget-id))
                                    ("amount" . "12.34")
                                    ("date" . "2026-12-23")
                                    ("description" . "coffee")))))
          (is (= 302 (first result)))
          (is (equal "/history" (second result)))
          ;; the fact, in the ledger:
          (let ((rows (budget::list-user-transactions user-id)))
            (is (= 1 (length rows)))
            (is (= -1234 (third (first rows))) "expense stores negative")
            (is (equal "coffee" (fifth (first rows))))
            (is (equal "2026-12-23" (fourth (first rows))))))))))

(test expense-post-refuses-garbage-and-negative-amounts
  "The p.2 form pre-fills $0.00, so an untouched submit records a $0
expense — faithful, if odd. Garbage and negatives are refusals with
the amount error code."
  (with-test-db ()
    (let ((user-id (fresh-test-user "picky")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly")))
        (dolist (bad '("abc" "-5.00" "12.3.4" ""))
          (let ((result (call-route "/expense" :method :post :user-id user-id
                                    :body-parameters
                                    `(("budget-id" . ,(format nil "~D" budget-id))
                                      ("amount" . ,bad)
                                      ("date" . "2026-12-23")))))
            (is (= 302 (first result)))
            (is (equal "/expense?error=amount" (second result))
                "garbage amounts bounce with the amount code")))
        ;; and nothing was written
        (is (= 0 (length (budget::list-user-transactions user-id))))))))

(test expense-post-refuses-foreign-and-bad-date-inputs
  "A budget that isn't the user's is not-yours; a tampered date is
date. Both are PRG redirects, both write nothing."
  (with-test-db ()
    (let ((user-id (fresh-test-user "mine"))
          (other-id (fresh-test-user "yours")))
      (let ((my-budget (budget::create-budget! user-id "mine" 50000 "monthly"))
            (their-budget (budget::create-budget! other-id "theirs" 50000 "monthly")))
        (let ((result (call-route "/expense" :method :post :user-id user-id
                                  :body-parameters
                                  `(("budget-id" . ,(format nil "~D" their-budget))
                                    ("amount" . "5.00")))))
          (is (= 302 (first result)))
          (is (equal "/expense?error=not-yours" (second result))))
        (let ((result (call-route "/expense" :method :post :user-id user-id
                                  :body-parameters
                                  `(("budget-id" . ,(format nil "~D" my-budget))
                                    ("amount" . "5.00")
                                    ("date" . "December 23th, 2026")))))
          (is (= 302 (first result)))
          (is (equal "/expense?error=date" (second result))))
        (is (= 0 (length (budget::list-user-transactions user-id))))
        (is (= 0 (length (budget::list-user-transactions other-id))))))))

(test expense-page-renders-the-error-banner
  "A refusal bounces to /expense?error=amount; the page must render
the banner explaining it — never a blank page, never a 500."
  (with-test-db ()
    (let ((user-id (fresh-test-user "banner")))
      (let ((result (call-route "/expense" :user-id user-id
                                :query-parameters '(("error" . "amount")))))
        (is (= 200 (first result)))
        (is (search "error-banner" (third result)))
        (is (search "not a dollar amount" (third result)))))))

;;; ---------------------------------------------------------------------
;;; Pay day (p.3).
;;; ---------------------------------------------------------------------

(test payday-page-warns-without-surplus-and-lists-sources
  "The residue has somewhere to go by construction — so with sources
but no surplus budget the page says so BEFORE the button is pressed.
With no sources at all it points at the budget page. With a surplus
set, the source dropdown lists every source with its amount and
frequency and the warning is gone."
  (with-test-db ()
    (let ((user-id (fresh-test-user "payday")))
      ;; no income sources at all:
      (let ((result (call-route "/payday" :user-id user-id)))
        (is (= 200 (first result)))
        (let ((html (third result)))
          (is (search "no income sources yet" html))
          (is (search "href='/budgets'" html) "points at the budget page")))
      ;; an income source but no surplus: the warning fires, the form
      ;; still renders with the source in the dropdown.
      (budget::create-income-source! user-id "job" 200000 "biweekly")
      (let ((result (call-route "/payday" :user-id user-id)))
        (is (= 200 (first result)))
        (let ((html (third result)))
          (is (search "no surplus budget set" html) "residue has nowhere to go")
          (is (search "job" html) "the source is in the dropdown")
          (is (search "$2000.00" html) "with its amount")
          (is (search "biweekly" html) "and its frequency")))
      ;; with a surplus set, the warning is gone:
      (let ((surplus (budget::create-budget! user-id "surplus" 1000 "monthly")))
        (budget::set-surplus-budget! user-id surplus)
        (let ((result (call-route "/payday" :user-id user-id)))
          (is (= 200 (first result)))
          (let ((html (third result)))
            (is (null (search "no surplus budget set" html)) "warning gone")
            (is (search "action='/payday'" html) "posting to the step-5 route")))))))

;;; ---------------------------------------------------------------------
;;; History (p.5) and edit (p.6).
;;; ---------------------------------------------------------------------

(test history-page-lists-the-ledger-newest-first
  "Every transaction, newest first, with the envelope named. The
payday tag marks automated rows (Decision 6: a payday is a row, and
its allocations are auditable)."
  (with-test-db ()
    (let ((user-id (fresh-test-user "historian")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly")))
        (budget::add-expense! budget-id 1000 :description "older" :tx-date "2026-12-01")
        (budget::add-expense! budget-id 2000 :description "newer" :tx-date "2026-12-20")
        (budget::add-credit! budget-id 50000 :description "allocation"
                             :tx-date "2026-12-21" :automated t)
        (let ((result (call-route "/history" :user-id user-id)))
          (is (= 200 (first result)))
          (let ((html (third result)))
            (is (search "newer" html))
            (is (search "older" html))
            (is (search "food" html) "the envelope is named")
            (is (search "'tag'" html) "the automated row carries the payday tag")
            ;; newest first: 12-21 allocation, 12-20 newer, 12-01 older
            (is (< (search "allocation" html) (search "newer" html)))
            (is (< (search "newer" html) (search "older" html)))))))))

(test history-edit-page-prefills-the-stored-row
  "p.6: 'the same UI as the transaction entry UI, just with values
already filled in.' The amount is the STORED signed value rendered
as dollars — editing history edits the fact itself."
  (with-test-db ()
    (let ((user-id (fresh-test-user "editor")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly")))
        (let ((tx-id (budget::add-expense! budget-id 1234
                                           :description "coffee"
                                           :tx-date "2026-12-23")))
          (let ((result (call-route (format nil "/history/~D/edit" tx-id)
                                    :user-id user-id)))
            (is (= 200 (first result)))
            (let ((html (third result)))
              (is (search "-$12.34" html) "the stored signed amount, pre-filled")
              (is (search "2026-12-23" html))
              (is (search "coffee" html))
              (is (search (format nil "action='/history/~D/edit'" tx-id) html))
              ;; the delete form lives on this page — a deliberate
              ;; second click, the zero-JS \"are you sure\"
              (is (search (format nil "action='/history/~D/delete'" tx-id) html)))))))))

(test history-edit-page-warns-on-automated-rows
  "Decision 6 / p.9: a row written by a payday gets the warning
before the user rewrites history."
  (with-test-db ()
    (let ((user-id (fresh-test-user "rewriter")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly")))
        (let ((manual-id (budget::add-expense! budget-id 500 :description "manual")))
          (let ((auto-id (budget::add-credit! budget-id 50000
                                              :description "allocation"
                                              :automated t)))
            ;; manual row: no warning
            (let ((html (third (call-route (format nil "/history/~D/edit" manual-id)
                                           :user-id user-id))))
              (is (null (search "written by a payday" html))))
            ;; automated row: warning present
            (let ((html (third (call-route (format nil "/history/~D/edit" auto-id)
                                           :user-id user-id))))
              (is (search "written by a payday" html)))))))))

(test history-edit-post-updates-the-row
  "Editing rewrites the fact: amount, date, description. PRG back to
/history, where the new fact shows."
  (with-test-db ()
    (let ((user-id (fresh-test-user "updater")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly")))
        (let ((tx-id (budget::add-expense! budget-id 1234
                                           :description "coffee"
                                           :tx-date "2026-12-23")))
          (let ((result (call-route (format nil "/history/~D/edit" tx-id)
                                    :method :post :user-id user-id
                                    :body-parameters
                                    `(("budget-id" . ,(format nil "~D" budget-id))
                                      ("amount" . "-9.99")
                                      ("date" . "2026-12-24")
                                      ("description" . "fancy coffee")))))
            (is (= 302 (first result)))
            (is (equal "/history" (second result)))
            (let ((row (budget::find-user-transaction tx-id user-id)))
              ;; editing history edits the fact itself: the submitted
              ;; SIGNED amount is stored as-is (-9.99 → -999)
              (is (= -999 (third row)))
              (is (equal "2026-12-24" (fourth row)))
              (is (equal "fancy coffee" (fifth row))))))))))

(test history-edit-post-refuses-garbage-and-foreign-rows
  "Garbage amount → the amount code on the edit page. Someone
else's row → gone: the join IS the ownership check, and a stranger's
id never resolves."
  (with-test-db ()
    (let ((user-id (fresh-test-user "guard"))
          (other-id (fresh-test-user "stranger")))
      (let ((my-budget (budget::create-budget! user-id "mine" 50000 "monthly"))
            (their-budget (budget::create-budget! other-id "theirs" 50000 "monthly")))
        (let ((my-tx (budget::add-expense! my-budget 500 :description "mine")))
          ;; garbage amount on my own row
          (let ((result (call-route (format nil "/history/~D/edit" my-tx)
                                    :method :post :user-id user-id
                                    :body-parameters
                                    `(("budget-id" . ,(format nil "~D" my-budget))
                                      ("amount" . "not money")))))
            (is (= 302 (first result)))
            (is (equal (format nil "/history/~D/edit?error=amount" my-tx)
                       (second result))))
          ;; my id on their row: gone
          (let ((result (call-route (format nil "/history/~D/edit" my-tx)
                                    :method :post :user-id other-id
                                    :body-parameters
                                    `(("budget-id" . ,(format nil "~D" their-budget))
                                      ("amount" . "5.00")))))
            (is (= 302 (first result)))
            (is (equal "/history?error=gone" (second result))))
          ;; and the row is untouched
          (is (= -500 (third (budget::find-user-transaction my-tx user-id)))))))))

(test history-delete-post-removes-the-row
  "Delete is a POST from the edit page's second form: the row leaves
the ledger entirely, PRG to history."
  (with-test-db ()
    (let ((user-id (fresh-test-user "eraser")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly")))
        (let ((tx-id (budget::add-expense! budget-id 500 :description "oops")))
          (let ((result (call-route (format nil "/history/~D/delete" tx-id)
                                    :method :post :user-id user-id)))
            (is (= 302 (first result)))
            (is (equal "/history" (second result)))
            (is (null (budget::find-user-transaction tx-id user-id)))))))))

;;; ---------------------------------------------------------------------
;;; Budgets (p.4).
;;; ---------------------------------------------------------------------

(test budgets-page-renders-cards-and-the-hidden-feature
  "The plan page: each envelope a card with its update form, the
rescale form (the hidden feature), and default/surplus/end buttons."
  (with-test-db ()
    (let ((user-id (fresh-test-user "planner")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly"
                                               :default-description "groceries")))
        (budget::set-default-budget! user-id budget-id)
        (let ((html (third (call-route "/budgets" :user-id user-id))))
          (is (search "food" html))
          (is (search "$500.00" html))
          (is (search "groceries" html) "the default description is shown")
          (is (search "default" html) "the default tag")
          (is (search (format nil "action='/budgets/~D/rescale'" budget-id) html)
              "the hidden feature is on the page")
          (is (search "rescales amount" html)))))))

(test budgets-page-shows-demand-per-income-source
  "The addition that should have existed from day one, on the page
where it would have been seen: the postmortem's envelopes ask
$3296.96 per paycheck against a $4279.60 paycheck — server-rendered,
zero JavaScript, the GET route untouched."
  (with-test-db ()
    (let ((user-id (fresh-test-user "demand-page")))
      (budget::create-income-source! user-id "work" 427960 "biweekly")
      (budget::create-budget! user-id "Tithe" 129260 "monthly")
      (budget::create-budget! user-id "Preston and Martina" 126000 "monthly")
      (budget::create-budget! user-id "LightSys" 20192 "monthly")
      (budget::create-budget! user-id "Mortgage" 271777 "monthly")
      (budget::create-budget! user-id "Stafford-Youtube" 159263 "monthly")
      (let ((surplus (budget::create-budget! user-id "Surplus" 0 "monthly")))
        (budget::set-surplus-budget! user-id surplus)
        (let ((html (third (call-route "/budgets" :user-id user-id))))
          (is (search "$3296.96" html) "the converted demand is on the page")
          (is (search "per paycheck" html) "stated in paycheck units"))))))

(test budgets-page-flags-over-subscription
  "Two monthly envelopes of $3,000 convert to $1,400 each — $2,800 of
demand against a $2,000 biweekly paycheck. The page flags the
over-subscription with the overage: the number that hid in the
database for a month, on the page where you would have seen it."
  (with-test-db ()
    (let ((user-id (fresh-test-user "over-ask")))
      (budget::create-income-source! user-id "Job" 200000 "biweekly")
      (budget::create-budget! user-id "Rent" 300000 "monthly")
      (budget::create-budget! user-id "Fun" 300000 "monthly")
      (let ((surplus (budget::create-budget! user-id "Surplus" 0 "weekly")))
        (budget::set-surplus-budget! user-id surplus)
        (let ((html (third (call-route "/budgets" :user-id user-id))))
          (is (search "$800.00" html) "the overage is on the page")
          (is (search "Over-subscribed" html) "flagged by name"))))))

(test budgets-post-creates-and-redirects
  "Creating an envelope is a form POST: 302 back to the plan page,
and the envelope exists."
  (with-test-db ()
    (let ((user-id (fresh-test-user "creator")))
      (let ((result (call-route "/budgets" :method :post :user-id user-id
                                :body-parameters
                                '(("name" . "savings")
                                  ("amount" . "1,000.00")
                                  ("timeframe" . "yearly")
                                  ("default-description" . "the nest egg")))))
        (is (= 302 (first result)))
        (is (equal "/budgets" (second result)))
        (let ((rows (budget::list-budgets user-id)))
          (is (= 1 (length rows)))
          (is (equal "savings" (second (first rows))))
          (is (= 100000 (third (first rows))) "commas parse")
          (is (equal "yearly" (fourth (first rows))))
          (is (equal "the nest egg" (fifth (first rows)))))))))

(test budgets-post-refuses-blank-names-and-unknown-timeframes
  "Refusals carry their code; nothing is written."
  (with-test-db ()
    (let ((user-id (fresh-test-user "refuser")))
      (flet ((post (name amount timeframe)
               (call-route "/budgets" :method :post :user-id user-id
                           :body-parameters
                           `(("name" . ,name)
                             ("amount" . ,amount)
                             ("timeframe" . ,timeframe)))))
        (let ((result (post "" "10.00" "monthly")))
          (is (= 302 (first result)))
          (is (equal "/budgets?error=name" (second result))))
        (let ((result (post "x" "abc" "monthly")))
          (is (= 302 (first result)))
          (is (equal "/budgets?error=amount" (second result))))
        (let ((result (post "x" "10.00" "fortnight")))
          (is (= 302 (first result)))
          (is (equal "/budgets?error=timeframe" (second result)))))
      (is (= 0 (length (budget::list-budgets user-id)))))))

(test budgets-update-post-keeps-the-timeframe
  "Save edits name/amount/description; the timeframe is rescale's
job, not save's — the row keeps its current one."
  (with-test-db ()
    (let ((user-id (fresh-test-user "tuner")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly"
                                               :default-description "old")))
        (let ((result (call-route (format nil "/budgets/~D/update" budget-id)
                                  :method :post :user-id user-id
                                  :body-parameters
                                  '(("name" . "groceries")
                                    ("amount" . "600.00")
                                    ("timeframe" . "yearly")
                                    ("default-description" . "new")))))
          (is (= 302 (first result)))
          (is (equal "/budgets" (second result)))
          (let ((row (budget::find-budget budget-id)))
            (is (equal "groceries" (second row)))
            (is (= 60000 (third row)))
            (is (equal "monthly" (fourth row)) "timeframe survives save")
            (is (equal "new" (fifth row)))))))))

(test budgets-rescale-post-rescales-the-amount
  "The hidden feature at the route: change the timeframe and the
amount rescales so the spending rate survives — the 30/365 day
convention, half-up. $36,500/year is exactly $3,000/month."
  (with-test-db ()
    (let ((user-id (fresh-test-user "rescaler")))
      (let ((budget-id (budget::create-budget! user-id "salary" 3650000 "yearly")))
        (let ((result (call-route (format nil "/budgets/~D/rescale" budget-id)
                                  :method :post :user-id user-id
                                  :body-parameters
                                  '(("timeframe" . "monthly")))))
          (is (= 302 (first result)))
          (is (equal "/budgets" (second result)))
          (let ((row (budget::find-budget budget-id)))
            ;; 3650000 × 30/365 = 300000, exactly
            (is (= 300000 (third row)))
            (is (equal "monthly" (fourth row)))))))))

(test budgets-default-and-surplus-buttons-work
  "Two buttons, two mutations: make default and make surplus. The
home page and the paycheck math read these pointers."
  (with-test-db ()
    (let ((user-id (fresh-test-user "pointer")))
      (let ((a (budget::create-budget! user-id "a" 1000 "monthly"))
            (b (budget::create-budget! user-id "b" 2000 "monthly")))
        (let ((result (call-route (format nil "/budgets/~D/default" a)
                                  :method :post :user-id user-id)))
          (is (= 302 (first result)))
          (is (equal "/budgets" (second result)))
          (is (= a (budget::default-budget-id user-id))))
        (let ((result (call-route (format nil "/budgets/~D/surplus" b)
                                  :method :post :user-id user-id)))
          (is (= 302 (first result)))
          (is (= b (budget::surplus-budget-id user-id))))))))

(test budgets-delete-post-soft-deletes-and-the-page-shows-it-ended
  "p.7: ending a budget is soft — deleted_at gets stamped, the row
and its history stay. The plan page moves it to the ended section;
the funds page retains it."
  (with-test-db ()
    (let ((user-id (fresh-test-user "ender")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly")))
        (let ((result (call-route (format nil "/budgets/~D/delete" budget-id)
                                  :method :post :user-id user-id)))
          (is (= 302 (first result)))
          (is (equal "/budgets" (second result)))
          ;; the row still exists, with deleted_at set:
          (let ((row (budget::find-budget budget-id)))
            (is-true row "the row still exists")
            (is-true (sixth row) "deleted_at is stamped"))
          ;; the plan page says so:
          (let ((html (third (call-route "/budgets" :user-id user-id))))
            (is (search "ended envelopes" html))
            (is (search "food" html)))
          ;; and the funds page retains it:
          (let ((html (third (call-route "/funds" :user-id user-id))))
            (is (search "food" html))
            (is (search "ended" html))))))))

;;; ---------------------------------------------------------------------
;;; Income.
;;; ---------------------------------------------------------------------

(test income-post-creates-and-updates
  "Where the money comes from: create a source, then update it. The
paycheck math knows three frequencies."
  (with-test-db ()
    (let ((user-id (fresh-test-user "earner")))
      (let ((result (call-route "/income" :method :post :user-id user-id
                                :body-parameters
                                '(("name" . "job")
                                  ("amount" . "2,000.00")
                                  ("timeframe" . "biweekly")))))
        (is (= 302 (first result)))
        (is (equal "/budgets" (second result)))
        (let ((row (first (budget::list-income-sources user-id))))
          (is (equal "job" (second row)))
          (is (= 200000 (third row)))
          (is (equal "biweekly" (fourth row)))
          ;; update:
          (let ((result (call-route (format nil "/income/~D/update" (first row))
                                    :method :post :user-id user-id
                                    :body-parameters
                                    '(("name" . "day job")
                                      ("amount" . "2500.00")
                                      ("timeframe" . "monthly")))))
            (is (= 302 (first result)))
            (let ((row (first (budget::list-income-sources user-id))))
              (is (equal "day job" (second row)))
              (is (= 250000 (third row)))
              (is (equal "monthly" (fourth row))))))))))

(test income-post-refuses-yearly-timeframes
  "The paycheck math knows weekly/biweekly/monthly — the schema's
CHECK has no yearly on purpose, and the route says so before the
constraint does."
  (with-test-db ()
    (let ((user-id (fresh-test-user "annual")))
      (let ((result (call-route "/income" :method :post :user-id user-id
                                :body-parameters
                                '(("name" . "salary")
                                  ("amount" . "52000.00")
                                  ("timeframe" . "yearly")))))
        (is (= 302 (first result)))
        (is (equal "/budgets?error=timeframe" (second result)))
        (is (= 0 (length (budget::list-income-sources user-id))))))))

(test income-delete-with-history-is-refused
  "The FK with no ON DELETE action IS the feature: a source that has
paid anything stays — the paydays point at it, and the ledger keeps
pointing at history. A source that never paid deletes fine."
  (with-test-db ()
    (let ((user-id (fresh-test-user "sacred")))
      (let ((paid (budget::create-income-source! user-id "paid" 100000 "biweekly"))
            (unused (budget::create-income-source! user-id "unused" 50000 "weekly")))
        ;; a payday points at the paid source:
        (budget::create-payday! user-id paid "2026-12-23" nil)
        ;; deleting it is refused with the history code:
        (let ((result (call-route (format nil "/income/~D/delete" paid)
                                  :method :post :user-id user-id)))
          (is (= 302 (first result)))
          (is (equal "/budgets?error=has-history" (second result)))
          (is-true (budget::find-income-source paid) "the source stays"))
        ;; the unused one deletes:
        (let ((result (call-route (format nil "/income/~D/delete" unused)
                                  :method :post :user-id user-id)))
          (is (= 302 (first result)))
          (is (equal "/budgets" (second result)))
          (is (null (budget::find-income-source unused))))))))

;;; ---------------------------------------------------------------------
;;; Funds (p.7).
;;; ---------------------------------------------------------------------

(test funds-page-shows-leftover-per-budget
  "Leftover per budget, computed live off the ledger; deleted budgets
retained with their ended marker. Charts land here in step 7."
  (with-test-db ()
    (let ((user-id (fresh-test-user "funds")))
      (let ((a (budget::create-budget! user-id "food" 50000 "monthly"))
            (b (budget::create-budget! user-id "fun" 10000 "weekly")))
        ;; leftover is the live SUM of the ledger (Decision 3): a $500
        ;; payday credit minus a $200 expense sums to $300.
        (budget::add-credit! a 50000 :description "payday" :automated t)
        (budget::add-expense! a 20000 :description "groceries")
        (budget::soft-delete-budget! b)
        (let ((result (call-route "/funds" :user-id user-id)))
          (is (= 200 (first result)))
          (let ((html (third result)))
            ;; food: $500 target, $300 leftover
            (is (search "$300.00" html))
            ;; fun: retained, ended marker present
            (is (search "fun" html))
            (is (search "ended" html))))))))

;;; ---------------------------------------------------------------------
;;; Static dispatch helpers.
;;; ---------------------------------------------------------------------

(test static-path-helper-recognizes-only-static
  "/static/ bypasses the gate (CSS is not a secret); nothing else
does. The check is a prefix check, exact to the slash."
  (is-true (budget::static-path-p "/static/style.css"))
  (is-true (budget::static-path-p "/static/"))
  (is-false (budget::static-path-p "/statics"))
  (is-false (budget::static-path-p "/"))
  (is-false (budget::static-path-p "/healthz")))

;;; ---------------------------------------------------------------------
;;; Step 7: the charts render as inline SVG inside the pages.
;;; ---------------------------------------------------------------------

(test home-page-embeds-the-last-month-chart-as-inline-svg
  "The home chart is server-side inline <svg> (Decisions 1 and 8):
with a default budget that has recent spend, the page carries the
line chart — viewBox with its case intact (cl-who would have
lowercased it; that is why the tags are format-assembled and spliced
raw), a polyline, and not one <script> tag."
  (with-test-db ()
    (let ((user-id (fresh-test-user "chart-home")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly")))
        (budget::set-default-budget! user-id budget-id)
        (budget::add-expense! budget-id 3000 :description "milk"
                              :tx-date (budget::iso-shift-days (budget::today-iso) -2))
        (let ((result (call-route "/" :user-id user-id)))
          (is (= 200 (first result)))
          (let ((html (third result)))
            (is (search "<svg" html) "the chart is inline SVG")
            (is (search "viewBox='0 0 640 240'" html)
                "viewBox case survived the raw splice")
            (is (search "<polyline" html) "the spending line is drawn")
            (is (null (search "<script" html)) "still zero JavaScript")))))))

(test funds-page-embeds-the-charts-as-inline-svg
  "The funds page carries the per-budget spending-vs-target lines and
the pie as inline <svg>, with a legend — and still zero JavaScript."
  (with-test-db ()
    (let ((user-id (fresh-test-user "chart-funds")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly")))
        (budget::add-expense! budget-id 20000 :description "groceries"
                              :tx-date (budget::today-iso))
        (let ((result (call-route "/funds" :user-id user-id)))
          (is (= 200 (first result)))
          (let ((html (third result)))
            (is (search "<svg" html) "the charts are inline SVG")
            (is (search "<polyline" html) "the spending line is drawn")
            (is (search "<path d=" html) "the pie drew slices")
            (is (search "chart-legend" html) "the legend is present")
            (is (null (search "<script" html)) "still zero JavaScript")))))))
