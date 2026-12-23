(defpackage :budget.test
  (:use :cl
        :fiveam)
  (:import-from :budget
                :*app*))
(in-package :budget.test)

(def-suite :budget
  :description "The budget app's test suite. No money function ships untested.")

(in-suite :budget)

(defun test-env (path &key (method :get)
                           (query-parameters nil)
                           (body-parameters nil)
                           (cookies nil))
  "A minimal lack env for calling the ningle app directly, without a
socket. This is the shape ningle, myway, and lack.request actually
read — the same keys src/web.lisp's bridge fills from hunchentoot."
  (list :request-method method
        :script-name ""
        :path-info path
        :query-string nil
        :server-name "localhost"
        :server-port 4242
        :server-protocol :http/1.1
        :url-scheme :http
        :remote-addr "127.0.0.1"
        :remote-port 55555
        :headers (make-hash-table :test 'equal)
        :query-parameters query-parameters
        :body-parameters body-parameters
        :cookies cookies
        :lack.session nil))

(test healthz-answers-ok
  "The plan's step-1 done criterion, minus the socket: the app answers
/healthz with 200 and \"ok\"."
  (let ((result (lack.component:call *app* (test-env "/healthz"))))
    (is (= 200 (first result)))
    (is (equal '("ok") (third result)))))

(test unknown-paths-404
  (let ((result (lack.component:call *app* (test-env "/no-such-thing"))))
    (is (= 404 (first result)))))

(test session-ids-are-unique-hex
  (let ((ids (loop repeat 256 collect (budget::make-session-id))))
    (is (= 256 (length (remove-duplicates ids :test #'string=))))
    (is (every (lambda (id)
                 (and (= 32 (length id))
                      (every (lambda (c) (find (char-upcase c) "0123456789ABCDEF" :test #'char=)) id)))
               ids))))

(test render-lack-body-flattens-every-shape
  "The bridge hands hunchentoot a string, whatever lack handed us.
Pin the shapes, including ningle's (NIL) 404 body — it must render
as nothing, not the string \"NIL\"."
  (is (string= "" (budget::render-lack-body nil)))
  (is (string= "ok" (budget::render-lack-body "ok")))
  (is (string= "" (budget::render-lack-body '(nil))))
  (is (string= "ab" (budget::render-lack-body '("a" "b")))))

(test split-sql-statements-splits-on-top-level-semicolons
  (is (equal '("CREATE TABLE a (x)" "CREATE TABLE b (y)")
             (budget::split-sql-statements
              "CREATE TABLE a (x); CREATE TABLE b (y);"))))

(test split-sql-statements-ignores-semicolons-in-comments
  "The schema's own PRAGMA comment contains a semicolon — a naive
split would shred it. Comments are skipped entirely."
  (is (equal '("PRAGMA foreign_keys = ON")
             (budget::split-sql-statements
              "PRAGMA foreign_keys = ON;   -- per-connection; also set in db.lisp, shown here for honesty"))))

(test split-sql-statements-keeps-quoted-semicolons-intact
  (is (equal '("INSERT INTO t (x) VALUES ('a;b')")
             (budget::split-sql-statements
              "INSERT INTO t (x) VALUES ('a;b');")))
  (is (equal '("INSERT INTO t (x) VALUES ('it''s;here')")
             (budget::split-sql-statements
              "INSERT INTO t (x) VALUES ('it''s;here');"))))

(test split-sql-statements-handles-missing-trailing-semicolon
  (is (equal '("CREATE TABLE z (w)")
             (budget::split-sql-statements "CREATE TABLE z (w)")))
  (is (null (budget::split-sql-statements "-- just a comment")))
  (is (null (budget::split-sql-statements
             (concatenate 'string "   " (string #\Newline) "  ")))))

(defun delete-step2-test-db ()
  "Remove the scratch database and its WAL sidecars."
  (dolist (suffix '("" "-wal" "-shm"))
    (ignore-errors
      (delete-file (parse-namestring
                    (concatenate 'string "/tmp/budget-step2-test.db" suffix))))))

(test schema-applies-cleanly-and-idempotently
  "The plan's step 2: src/schema/schema.sql applies at boot, and
applying it twice is booting once. Five tables, one index, foreign
keys enforced (an orphan budget insert must fail), WAL on."
  (delete-step2-test-db)
  (let ((db (budget::open-db #p"/tmp/budget-step2-test.db")))
    (unwind-protect
         (progn
           (budget::apply-schema db)
           (budget::apply-schema db) ; idempotent: booting twice is booting once
           (let ((tables (sort (mapcar #'first
                                       (sqlite:execute-to-list
                                        db "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'"))
                               #'string<)))
             (is (equal '("budgets" "income_sources" "paydays" "transactions" "users")
                        tables)))
           (let ((indexes (mapcar #'first
                                  (sqlite:execute-to-list
                                   db "SELECT name FROM sqlite_master WHERE type='index' AND name NOT LIKE 'sqlite_%'"))))
             (is (equal '("idx_transactions_budget_date") indexes)))
           (is (= 1 (first (first (sqlite:execute-to-list db "PRAGMA foreign_keys")))))
           (is (string-equal "wal" (first (first (sqlite:execute-to-list db "PRAGMA journal_mode")))))
           ;; Foreign keys are enforced, not suggested: a budget
           ;; pointing at a nonexistent user must die.
           (let ((signaled nil))
             (handler-case
                 (sqlite:execute-non-query
                  db "INSERT INTO budgets (user_id, name, amount_cents, timeframe) VALUES (999, 'orphan', 100, 'monthly')")
               (sqlite:sqlite-error () (setf signaled t)))
             (is-true signaled "orphan budget insert must signal a sqlite error")))
      (sqlite:disconnect db)
      (delete-step2-test-db))))

(test session-create-lookup-destroy-roundtrips
  "Sessions live in a hash keyed by sid; create must be findable and
destroy must actually remove."
  (let ((sid (budget::session-create)))
    (is (hash-table-p (budget::session-lookup sid)))
    (budget::session-destroy sid)
    (is (null (budget::session-lookup sid)))))
