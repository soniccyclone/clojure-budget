;;; Boot the budget app:
;;;
;;;     sbcl --load run.lisp
;;;
;;; Quicklisp comes from ~/.sbclrc — that is why this must be --load
;;; and never --script (--script skips the rc file, and then there is
;;; no Quicklisp and no ningle).

(require :asdf)

;; Register this repo so Quicklisp/asdf can find :budget. The directory
;; holding run.lisp is the system root; budget.asd sits right there.
(let* ((root (make-pathname :name nil :type nil
                            :defaults (or *load-truename*
                                          *default-pathname-defaults*)))
       (root-string (namestring root)))
  (unless (some (lambda (entry) (string= root-string (namestring entry)))
                asdf:*central-registry*)
    (push root asdf:*central-registry*)))

(unless (find-package :quicklisp)
  (error "Quicklisp is not loaded. Run `sbcl --load run.lisp' (which reads ~/.sbclrc), not --script."))

(ql:quickload :budget)

(budget:init-db)
(budget:start-server)

(format t "~&budget is up on http://~a:4242/healthz~%"
        (or (sb-ext:posix-getenv "BUDGET_ADDRESS") "127.0.0.1"))
(format t "~&database: ~a~%" (budget:db-pathname))
(format t "~&Ctrl-C or kill the process to stop.~%")
(force-output t)

;; Keep the process alive. hunchentoot runs its acceptors on threads;
;; when --load finishes and this file's top level ends, SBCL would
;; otherwise walk away (and with a non-tty stdin, exit).
(loop (sleep 86400))
