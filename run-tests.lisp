;;; Run the budget app's tests:
;;;
;;;     sbcl --load run-tests.lisp
;;;
;;; Same contract as run.lisp: --load reads ~/.sbclrc, so Quicklisp is
;;; there (--script would skip it and there would be no Quicklisp). This
;;; registers the repo the same way run.lisp does, loads the test
;;; system, and runs the :budget fiveam suite. No money function ships
;;; untested.

(require :asdf)

;; Register this repo so asdf can find :budget and :budget/test. The
;; directory holding this file is the system root; budget.asd sits right
;; there.
(let* ((root (make-pathname :name nil :type nil
                            :defaults (or *load-truename*
                                          *default-pathname-defaults*)))
       (root-string (namestring root)))
  (unless (some (lambda (entry) (string= root-string (namestring entry)))
                asdf:*central-registry*)
    (push root asdf:*central-registry*)))

(unless (find-package :quicklisp)
  (error "Quicklisp is not loaded. Run `sbcl --load run-tests.lisp' (which reads ~/.sbclrc), not --script."))

(ql:quickload :budget/test)

(fiveam:run! :budget)
