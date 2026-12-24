;;; Probe 4 — budget.db untouched, provably.
;;;
;;; Run:  DUMP_DB=/tmp/opencode/payday-verify/before.db \
;;;       sbcl --load .necklace/2026-12-24-payday-unit-mismatch/repl/04-budget-db-untouched.lisp \
;;;       > /tmp/opencode/payday-verify/before.txt
;;;
;;; The plan's verification pins a read-only dump before and after the
;;; change, diffed. The original budget.db is never opened by this
;;; script: it is copied (the -wal sidecar is 0 bytes, so the copy is
;;; faithful) and the COPY is dumped. Every row of every table, in id
;;; order, deterministic output. Run it twice — once before the change,
;;; once after — and diff.

(require :asdf)

(let* ((truename *load-truename*)
       (dir (pathname-directory truename))
       (root-dir (subseq dir 0 (- (length dir) 3)))
       (root (make-pathname :name nil :type nil :version :newest
                            :defaults truename
                            :directory root-dir)))
  (unless (some (lambda (entry) (string= (namestring root) (namestring entry)))
                asdf:*central-registry*)
    (push root asdf:*central-registry*)))

(ql:quickload :budget)

(in-package :budget)

(defparameter *dump-tables*
  '(("users" . "id, name, pw_hash, default_budget_id, surplus_budget_id")
    ("budgets" . "id, user_id, name, amount_cents, timeframe, default_description, deleted_at")
    ("income_sources" . "id, user_id, name, amount_cents, timeframe")
    ("paydays" . "id, user_id, income_source_id, payday_date, note")
    ("transactions" . "id, budget_id, amount_cents, tx_date, description, automated, payday_id")))

(defun run ()
  (let ((path (uiop:getenv "DUMP_DB")))
    (unless path
      (error "set DUMP_DB to the COPY to dump — never budget.db itself"))
    (let ((d (sqlite:connect path)))
      (unwind-protect
           (progn
             (dolist (pair *dump-tables*)
               (format t "~&=== ~A ===~%" (car pair))
               (dolist (row (sqlite:execute-to-list
                              d (format nil "SELECT ~A FROM ~A ORDER BY id"
                                        (cdr pair) (car pair))))
                 (format t "~{~A~^ | ~}~%"
                         (map 'list (lambda (v) (if (null v) "NULL" v)) row)))))
        (sqlite:disconnect d)))))

(run)
