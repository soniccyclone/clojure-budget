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
               (:file "src/web")))

(defsystem "budget/test"
  :description "Tests for the budget app."
  :depends-on ("budget"
               "fiveam")
  :components ((:file "test/budget")))
