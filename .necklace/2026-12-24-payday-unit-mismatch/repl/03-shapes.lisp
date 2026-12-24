;;; Probe 3 — row shapes, over-subscription shape, and the page gap.
;;;
;;; Run:  sbcl --load .necklace/2026-12-24-payday-unit-mismatch/repl/03-shapes.lisp
;;;
;;; Three questions with observable answers:
;;;   1. Do list-budgets / list-income-sources rows have the shapes the
;;;      plan's fix sketch indexes into? (budget: id name amount
;;;      timeframe default_description deleted_at; income: id name
;;;      amount timeframe)
;;;   2. What does the over-subscribed scenario look like TODAY, raw?
;;;      (weekly 70000/50000/10000 against a 200000 biweekly paycheck:
;;;      everything fills, 70000 residue — the wrong shape the test
;;;      rewrite exists to replace)
;;;   3. Does the budgets page show any demand-vs-paycheck math today?
;;;      (item 2's gap — expect silence)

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

(defparameter *probe-db* "/tmp/budget-necklace-probe.db")

(defmacro with-probe-db (() &body body)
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
      ;; --- 1. row shapes -------------------------------------------------
      (let ((source (create-income-source! user "work" 427960 "biweekly")))
        (declare (ignore source))
        (create-budget! user "Tithe" 129260 "monthly"
                        :default-description "church")
        (set-surplus-budget! user (create-budget! user "Surplus" 0 "monthly"))
        (format t "~&=== list-budgets row (positional) ===~%  ~S~%"
                (first (list-budgets user)))
        (format t "=== list-income-sources row (positional) ===~%  ~S~%"
                (first (list-income-sources user))))

      ;; --- 2. over-subscription, today, raw ------------------------------
      (let* ((u (create-user! "ovs" "hunter2"))
             (source (create-income-source! u "Job" 200000 "biweekly"))
             (b1 (create-budget! u "Fun Money" 70000 "weekly"))
             (b2 (create-budget! u "Gas" 50000 "weekly"))
             (b3 (create-budget! u "Groceries" 10000 "weekly"))
             (surplus (create-budget! u "Surplus" 0 "weekly")))
        (set-surplus-budget! u surplus)
        (process-payday u source)
        (format t "~&=== over-subscribed scenario TODAY (raw units) ===~%")
        (format t "  b1 ~D | b2 ~D | b3 ~D | surplus ~D~%"
                (leftover-cents b1) (leftover-cents b2)
                (leftover-cents b3) (leftover-cents surplus))
        (format t "  (fixed math would be: 140000 | 100000->60000 partial | 0 | 0)~%"))

      ;; --- 3. the budgets page, today ------------------------------------
      (let* ((u (create-user! "pageuser" "hunter2"))
             (source (create-income-source! u "work" 427960 "biweekly"))
             (tithe (create-budget! u "Tithe" 129260 "monthly"))
             (surplus (create-budget! u "Surplus" 0 "monthly")))
        (declare (ignore source tithe))
        (set-surplus-budget! u surplus)
        (let ((html (render-budgets-page u)))
          (format t "~&=== budgets page: demand-vs-paycheck math? ===~%")
          (dolist (needle '("per paycheck" "demand" "ask for" "over-subscri"))
            (format t "  contains ~S: ~A~%"
                    needle (search needle html :test #'char-equal))))))))

(run)
