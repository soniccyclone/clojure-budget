(in-package :budget)

;;; =====================================================================
;;; db.lisp — one SQLite file, one connection, one mutex.
;;;
;;; The app runs on a laptop you leave plugged in: single user, single
;;; machine, local disk. That is the topology SQLite was built for, so
;;; there is no daemon and no ORM. hunchentoot serves requests on
;;; threads, and a cl-sqlite connection is not thread-safe, so every
;;; query queues behind *db-lock*. WAL mode for crash safety, foreign
;;; keys enforced rather than suggested.
;;; =====================================================================

(defparameter *db* nil
  "The one open connection. Set by init-db at boot; nil until then.")

(defparameter *db-lock* (bt:make-recursive-lock "budget-db")
  "Serializes every statement on the single connection. Recursive so
that reading inside a with-db-transaction — allocation must see the
state it is about to write — does not deadlock.")

(defun db-pathname ()
  "The database file: BUDGET_DB if set, else budget.db next to the app.
One file you back up with cp (well, sqlite3's .backup — see README)."
  (let ((env (sb-ext:posix-getenv "BUDGET_DB")))
    (if (and env (plusp (length env)))
        (pathname env)
        (asdf:system-relative-pathname :budget "budget.db"))))

(defun db ()
  "The open connection. Signals loudly if init-db never ran, rather
than letting a nil deref surface three layers down."
  (or *db*
      (error "budget database not initialized — call (budget:init-db) first")))

;;; ---------------------------------------------------------------------
;;; Schema.
;;; ---------------------------------------------------------------------

(defparameter *schema-pathname*
  (asdf:system-relative-pathname :budget "src/schema/schema.sql")
  "The schema file, applied idempotently at boot. Every CREATE inside
carries IF NOT EXISTS, so applying it twice is booting once.")

(defun sql-noise-p (s)
  "True for chunks with nothing executable in them: whitespace only,
or a comment whose text we skipped. A statement with no letters is
noise."
  (let ((trimmed (string-trim '(#\Space #\Tab #\Newline #\Return #\Page) s)))
    (or (zerop (length trimmed))
        (not (some #'alpha-char-p trimmed)))))

(defun copy-sql-quoted (text start out quote)
  "Copy the quoted run starting at TEXT[START] — which is the opening
QUOTE character — into the stream OUT, honoring doubled quotes as
escapes. Returns the index just past the closing quote, or the end of
text if the run never closes."
  (let ((i start)
        (len (length text)))
    (write-char (char text i) out)
    (incf i)
    (loop while (< i len)
          for c = (char text i) do
            (write-char c out)
            (incf i)
            (cond
              ;; A doubled quote inside the run is an escaped quote:
              ;; consume both and keep copying.
              ((and (char= c quote) (< i len) (char= (char text i) quote))
               (write-char quote out)
               (incf i))
              ;; The closing quote.
              ((char= c quote)
               (return i))
              (t nil)))
    i))

(defun split-sql-statements (text)
  "Split a SQL script into statements on top-level semicolons.
Quote- and comment-aware: a semicolon inside a quoted string or a
-- line comment is not a statement boundary (the schema's PRAGMA
comment literally contains one). Block comments are not handled —
the schema does not use them, and if it ever does, this test suite
is where we find out."
  (loop with statements = '()
        with out = (make-string-output-stream)
        with i = 0
        with len = (length text)
        while (< i len)
        do (let ((c (char text i)))
             (cond
               ;; -- line comment: skip to (not including) the newline.
               ((and (char= c #\-) (< (1+ i) len) (char= (char text (1+ i)) #\-))
                (loop while (and (< i len) (char/= (char text i) #\Newline))
                      do (incf i)))
               ;; Single-quoted string or double-quoted identifier:
               ;; copy verbatim, escapes included.
               ((char= c #\')
                (setf i (copy-sql-quoted text i out #\')))
               ((char= c #\")
                (setf i (copy-sql-quoted text i out #\")))
               ;; Semicolon: statement boundary.
               ((char= c #\;)
                (push (string-trim '(#\Space #\Tab #\Newline #\Return)
                                   (get-output-stream-string out))
                      statements)
                (setf out (make-string-output-stream))
                (incf i))
               (t
                (write-char c out)
                (incf i))))
        finally (progn
                  ;; Whatever trails the last semicolon is still a
                  ;; statement if it has anything in it.
                  (push (string-trim '(#\Space #\Tab #\Newline #\Return)
                                     (get-output-stream-string out))
                        statements)
                  (return (remove-if #'sql-noise-p (nreverse statements))))))

(defun apply-schema (db)
  "Apply src/schema/schema.sql to DB, one statement at a time.
Idempotent by construction: every CREATE in the file carries
IF NOT EXISTS."
  (dolist (statement (split-sql-statements
                       (alexandria:read-file-into-string *schema-pathname*)))
    (sqlite:execute-non-query db statement)))

;;; ---------------------------------------------------------------------
;;; Connection lifecycle.
;;; ---------------------------------------------------------------------

(defun open-db (pathname)
  "Connect to PATHNAME and set the pragmas the app depends on: WAL for
crash safety and concurrent readers, foreign keys enforced. Both are
set on every connection — foreign_keys is per-connection, WAL lives
in the file but we ask every time."
  (let ((db (sqlite:connect pathname :busy-timeout 5000)))
    (sqlite:execute-non-query db "PRAGMA journal_mode=WAL")
    (sqlite:execute-non-query db "PRAGMA foreign_keys=ON")
    db))

(defun init-db ()
  "Open the database, set the pragmas, apply the schema. Called once
at boot from run.lisp; safe to call twice."
  (or *db*
      (let ((db (open-db (db-pathname))))
        (apply-schema db)
        (setf *db* db)
        db)))

(defmacro with-db ((db) &body body)
  "Evaluate BODY holding the database mutex, with DB bound to the open
connection. Every query in the app queues behind this lock — one
connection, many threads, no surprises. The RECURSIVE variant of
with-lock-held: reading inside a with-db-transaction (the payday
engine's domain calls) re-enters on the same thread, and a plain
lock would signal \"Recursive lock attempt\"."
  `(bt:with-recursive-lock-held (*db-lock*)
     (let ((,db (db)))
       ,@body)))

(defmacro with-db-transaction (() &body body)
  "Run BODY inside a single SQLite transaction. BEGIN IMMEDIATE takes
the write lock up front, so no reader ever sees a half-applied payday;
any error rolls the whole thing back and re-signals. This is the
payday engine's atomicity: the payday row plus its credit
transactions, or nothing at all."
  `(with-db (d)
     (sqlite:execute-non-query d "BEGIN IMMEDIATE")
     (handler-case
         (prog1
             (progn ,@body)
           (sqlite:execute-non-query d "COMMIT"))
       (error (c)
         (sqlite:execute-non-query d "ROLLBACK")
         (error c)))))
