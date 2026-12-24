;;; Probe 1 — reproduce the unit bug on a live process.
;;;
;;; Run:  sbcl --load .necklace/2026-12-24-payday-unit-mismatch/repl/01-reproduce.lisp
;;;
;;; The postmortem's exact scenario on a scratch database: income
;;; "work" 427960 cents BIWEEKLY, five monthly envelopes summing to
;;; 706492, one surplus budget. Real process-payday, real schema, real
;;; transaction writes — into /tmp, never into budget.db.
;;;
;;; Buggy expectation:  Tithe 129260 | P&M 126000 | LightSys 20192 |
;;; Mortgage 152508 (capped partial) | stand-in 0 | Surplus 0.
;;; Converted expectation (the fix): 60321 | 58800 | 9423 | 126829 |
;;; 74323 | Surplus 98264.

(require :asdf)

;; Register the repo the way run-tests.lisp does — the script lives
;; three directory levels below the root (.necklace/<slug>/repl/).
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

(defparameter *probe-db* "/tmp/budget-necklace-probe.db")

(defmacro with-probe-db (() &body body)
  "A scratch database, schema applied, globals restored. budget.db is
not a word here."
  `(let ((*db* (open-db *probe-db*))
         (*pbkdf2-iterations* 1000))
     (unwind-protect
          (progn (apply-schema *db*) ,@body)
       (sqlite:disconnect *db*)
       (setf *db* nil)
       (dolist (suffix '("" "-wal" "-shm"))
         (ignore-errors
          (delete-file (parse-namestring
                        (concatenate 'string *probe-db* suffix))))))))

(defun run ()
  (with-probe-db ()
    (let ((user (create-user! "probe" "hunter2")))
      (let* ((source (create-income-source! user "work" 427960 "biweekly"))
             (tithe (create-budget! user "Tithe" 129260 "monthly"))
             (pm    (create-budget! user "Preston and Martina" 126000 "monthly"))
             (lsys  (create-budget! user "LightSys" 20192 "monthly"))
             (mort  (create-budget! user "Mortgage" 271777 "monthly"))
             (tail  (create-budget! user "Stafford-Youtube" 159263 "monthly"))
             (surplus (create-budget! user "Surplus" 0 "monthly")))
        (set-surplus-budget! user surplus)
        (let ((payday-id (process-payday user source :payday-date "2026-12-23")))
          (format t "~&--- leftover-cents after one press ---~%")
          (dolist (pair (list (cons "Tithe" tithe) (cons "P&M" pm)
                              (cons "LightSys" lsys) (cons "Mortgage" mort)
                              (cons "tail(5-14)" tail) (cons "Surplus" surplus)))
            (format t "  ~12s ~8d~%" (car pair) (leftover-cents (cdr pair))))
          (format t "~&--- transactions written by payday ~D ---~%" payday-id)
          (with-db (d)
            (let ((rows (sqlite:execute-to-list
                         d "SELECT budget_id, amount_cents FROM transactions
                            WHERE payday_id = ? ORDER BY id" payday-id)))
              (dolist (row rows)
                (format t "  budget ~D : ~D~%" (first row) (second row)))
              (format t "  SUM: ~D (paycheck was 427960)~%"
                      (reduce #'+ rows :key #'second)))))))))

(run)
