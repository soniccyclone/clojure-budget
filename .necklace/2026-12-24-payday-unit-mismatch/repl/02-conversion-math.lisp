;;; Probe 2 — the conversion math the fix will ride on.
;;;
;;; Run:  sbcl --load .necklace/2026-12-24-payday-unit-mismatch/repl/02-conversion-math.lisp
;;;
;;; Pure rescale-amount calls, no database. The plan pins exact cents
;;; for every test it intends to write; this probe checks each pinned
;;; number against the live function. If any pin is wrong, the plan is
;;; wrong and the ledger says so.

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

(defun pin (got expected what)
  (format t "~&~A: got ~D, expected ~D — ~A~%"
          what got expected
          (if (= got expected) "PIN HOLDS" "*** PLAN IS WRONG ***")))

(defun run ()
  (format t "~&=== regression scenario: monthly -> biweekly (x14/30, half-up) ===~%")
  (pin (rescale-amount 129260 "monthly" "biweekly") 60321 "Tithe")
  (pin (rescale-amount 126000 "monthly" "biweekly") 58800 "Preston and Martina")
  (pin (rescale-amount 20192  "monthly" "biweekly")  9423 "LightSys")
  (pin (rescale-amount 271777 "monthly" "biweekly") 126829 "Mortgage")
  (pin (rescale-amount 159263 "monthly" "biweekly")  74323 "tail (envelopes 5-14)")
  (let ((sum (+ 60321 58800 9423 126829 74323)))
    (pin sum 329696 "converted sum")
    (pin (- 427960 sum) 98264 "residue to Surplus"))

  (format t "~&=== drift pin: three 100000-cent monthly envelopes, biweekly paycheck 200000 ===~%")
  (pin (rescale-amount 100000 "monthly" "biweekly") 46667 "each of three")
  (let ((sum (* 3 46667)))
    (format t "sum ~D vs exact 140000 — drift of ~D cent(s); residue ~D (plan pins 59999)~%"
            sum (- sum 140000) (- 200000 sum)))

  (format t "~&=== timeframe grid: both extremes of the legal range ===~%")
  (pin (rescale-amount 36500 "yearly" "biweekly") 1400 "yearly->biweekly (x14/365)")
  (pin (rescale-amount 20000 "biweekly" "monthly") 42857 "biweekly->monthly (x30/14)")
  (pin (rescale-amount 12345 "monthly" "monthly") 12345 "same-timeframe identity")

  (format t "~&=== the existing test scenario's numbers, converted ===~%")
  (pin (rescale-amount 50000 "weekly" "biweekly") 100000 "Fun Money")
  (pin (rescale-amount 10000 "weekly" "biweekly")  20000 "Gas")
  (pin (- 200000 100000 20000) 80000 "residue")

  (format t "~&=== over-subscribed scenario, converted ===~%")
  (pin (rescale-amount 70000 "weekly" "biweekly") 140000 "budget 1")
  (pin (rescale-amount 50000 "weekly" "biweekly") 100000 "budget 2")
  (pin (rescale-amount 10000 "weekly" "biweekly")  20000 "budget 3"))

(run)
