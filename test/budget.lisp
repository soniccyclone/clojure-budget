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
                           (cookies nil)
                           (session nil))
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
        :lack.session session))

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

;;; ---------------------------------------------------------------------
;;; Auth: hashing, user rows, and the register/login/logout routes.
;;; ---------------------------------------------------------------------

(defparameter *scratch-db-path* "/tmp/budget-auth-test.db")

(defun delete-db-files (base)
  "Remove BASE and its WAL sidecars."
  (dolist (suffix '("" "-wal" "-shm"))
    (ignore-errors
      (delete-file (parse-namestring (concatenate 'string base suffix))))))

(defmacro with-test-db (() &body body)
  "Run BODY against a scratch database: schema applied, PBKDF2
iterations dropped so the suite stays quick, globals restored after."
  `(let ((budget::*db* (budget::open-db *scratch-db-path*))
         (budget::*pbkdf2-iterations* 1000))
     (unwind-protect
          (progn
            (budget::apply-schema budget::*db*)
            ,@body)
       (sqlite:disconnect budget::*db*)
       (setf budget::*db* nil)
       (delete-db-files *scratch-db-path*))))

(test password-hash-roundtrips
  (let ((budget::*pbkdf2-iterations* 1000))
    (let ((combined (budget::hash-password "hunter2")))
      (is-true (budget::verify-password "hunter2" combined))
      (is-false (budget::verify-password "wrong" combined))
      ;; fresh salt every call: two hashes of one password differ...
      (is (string/= combined (budget::hash-password "hunter2")))
      ;; ...and the combined string names its own algorithm and count
      (is (search "SHA256" combined))
      (is (search "1000" combined)))))

(test user-rows-roundtrip
  (with-test-db ()
    (is (= 0 (budget::user-count)))
    (let ((id (budget::create-user! "nathan" "hunter2")))
      (is (integerp id))
      (is (= 1 (budget::user-count)))
      (let ((user (budget::find-user-by-name "nathan")))
        (is (equal id (first user)))
        (is (equal "nathan" (second user)))
        (is (stringp (third user))))
      (is (null (budget::find-user-by-name "nobody")))
      (is (budget::authenticate "nathan" "hunter2"))
      (is (null (budget::authenticate "nathan" "wrong")))
      (is (null (budget::authenticate "nobody" "hunter2"))))))

(test register-route-opens-while-no-users-exist
  (with-test-db ()
    (let ((result (lack.component:call *app* (test-env "/register"))))
      (is (= 200 (first result)))
      (is (search "/register" (budget::render-lack-body (third result)))))))

(test register-route-closes-once-a-user-exists
  (with-test-db ()
    (budget::create-user! "nathan" "hunter2")
    (let ((result (lack.component:call *app* (test-env "/register"))))
      (is (= 302 (first result)))
      (is (equal "/login" (getf (second result) :location))))))

(test register-route-rejects-blank-fields-via-prg
  (with-test-db ()
    (let ((result (lack.component:call *app*
                     (test-env "/register" :method :post
                                :body-parameters '(("name" . "  ") ("password" . ""))))))
      (is (= 302 (first result)))
      (is (equal "/register?error=1" (getf (second result) :location))))))

(test register-route-creates-user-and-session
  (with-test-db ()
    (let ((budget::*outgoing-cookies* '()))
      (let ((result (lack.component:call *app*
                       (test-env "/register" :method :post
                                  :body-parameters '(("name" . "nathan")
                                                     ("password" . "hunter2"))))))
        (is (= 302 (first result)))
        (is (equal "/" (getf (second result) :location)))
        ;; a session cookie was queued for the bridge to set...
        (is (= 1 (length budget::*outgoing-cookies*)))
        ;; ...and the user really exists, with a working hash
        (is (= 1 (budget::user-count)))
        (is (budget::authenticate "nathan" "hunter2"))))))

(test login-route-rejects-wrong-password
  (with-test-db ()
    (budget::create-user! "nathan" "hunter2")
    (let ((result (lack.component:call *app*
                     (test-env "/login" :method :post
                                :body-parameters '(("name" . "nathan")
                                                   ("password" . "wrong"))))))
      (is (= 302 (first result)))
      (is (equal "/login?error=1" (getf (second result) :location))))))

(test login-route-opens-a-session
  (with-test-db ()
    (budget::create-user! "nathan" "hunter2")
    (let ((budget::*outgoing-cookies* '()))
      (let ((result (lack.component:call *app*
                       (test-env "/login" :method :post
                                  :body-parameters '(("name" . "nathan")
                                                     ("password" . "hunter2"))))))
        (is (= 302 (first result)))
        (is (equal "/" (getf (second result) :location)))
        (is (= 1 (length budget::*outgoing-cookies*)))))))

(test login-page-defers-to-existing-session
  (let ((session (make-hash-table :test 'equal)))
    (setf (gethash "user-id" session) 1)
    (let ((result (lack.component:call *app* (test-env "/login" :session session))))
      (is (= 302 (first result)))
      (is (equal "/" (getf (second result) :location))))))

(test logout-route-destroys-the-session
  (with-test-db ()
    (multiple-value-bind (sid session) (budget::session-create)
      (setf (gethash "user-id" session) 1)
      (let ((budget::*current-sid* sid)
            (budget::*outgoing-cookies* '()))
        (let ((result (lack.component:call *app*
                         (test-env "/logout" :method :post))))
          (is (= 302 (first result)))
          (is (equal "/login" (getf (second result) :location)))
          ;; the session is gone from the store...
          (is (null (budget::session-lookup sid)))
          ;; ...and a clearing cookie was queued
          (is (= 1 (length budget::*outgoing-cookies*)))
          (is-true (getf (first budget::*outgoing-cookies*) :clear)))))))

(test home-route-defers-to-login-without-a-session
  "The gate in the dispatcher is the real enforcement (verified by
curl in the manual pass); this pins the route's own defense in depth."
  (let ((result (lack.component:call *app* (test-env "/"))))
    (is (= 302 (first result)))
    (is (equal "/login" (getf (second result) :location)))))

(test home-route-greets-the-session-user
  ;; The real home page (step 6) queries the ledger for the default
  ;; budget's leftover, so the test seeds one — the placeholder it
  ;; replaced never touched the database.
  (with-test-db ()
    (let ((user-id (budget::create-user! "nathan" "hunter2")))
      (let ((session (make-hash-table :test 'equal)))
        (setf (gethash "user-id" session) user-id
              (gethash "user-name" session) "nathan")
        (let ((result (lack.component:call *app* (test-env "/" :session session))))
          (is (= 200 (first result)))
          (is (search "nathan" (budget::render-lack-body (third result)))))))))

(test login-page-renders-the-error-branch
  "The PRG error path must actually render: a 500 here once shipped
because conditional HTML inside cl-who needs an htm wrapper. Pinned
so it never ships again."
  (with-test-db ()
    (let ((result (lack.component:call *app*
                     (test-env "/login" :query-parameters '(("error" . "1"))))))
      (is (= 200 (first result)))
      (let ((html (budget::render-lack-body (third result))))
        (is (search "wrong name or password" html))
        (is (search "<form" html))
        ;; no users yet, so the page must offer registration
        (is (search "/register" html))))))

(test register-page-renders-the-error-branch
  (with-test-db ()
    (let ((result (lack.component:call *app*
                     (test-env "/register" :query-parameters '(("error" . "1"))))))
      (is (= 200 (first result)))
      (is (search "name and password are both required"
                  (budget::render-lack-body (third result)))))))
