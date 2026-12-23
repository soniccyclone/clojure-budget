(defsystem "budget"
  :description "Single-user budget app: SBCL + SQLite, server-rendered HTML, zero JavaScript."
  :author "nathan"
  :license "GPL-2.0"
  :depends-on ("alexandria"
               "bordeaux-threads"
               "cl-who"
               "flexi-streams"
               "hunchentoot"
               "ironclad"
               "lack"
               "local-time"
               "ningle"
               "quri"
               "sqlite")
  :serial t
  :components ((:file "src/package")
               (:file "src/db")
               (:file "src/auth")
               (:file "src/domain/dates")
               (:file "src/domain/budgets")
               (:file "src/domain/transactions")
               (:file "src/domain/income")
               (:file "src/domain/leftover")
               (:file "src/domain/payday")
               (:file "src/web")))

(defsystem "budget/test"
  :description "Tests for the budget app."
  :depends-on ("budget"
               "fiveam")
  :serial t
  :components ((:file "test/budget")
               (:file "test/domain")))
