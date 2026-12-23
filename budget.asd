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
               (:file "src/domain/money")
               (:file "src/domain/budgets")
               (:file "src/domain/transactions")
               (:file "src/domain/income")
               (:file "src/domain/leftover")
               (:file "src/domain/payday")
               ;; Charts before templates: the templates call
               ;; render-home-chart / render-funds-charts at runtime;
               ;; compiling charts first keeps those symbols defined
               ;; when the templates compile.
               (:file "src/charts")
               ;; Templates before web.lisp: the routes call render-*
               ;; functions, and cl-who's htm/str/esc are macrolets —
               ;; every template function owns its own output context.
               (:file "src/templates/layout")
               (:file "src/templates/home")
               (:file "src/templates/expense")
               (:file "src/templates/payday")
               (:file "src/templates/history")
               (:file "src/templates/budgets")
               (:file "src/templates/funds")
               (:file "src/web")))

(defsystem "budget/test"
  :description "Tests for the budget app."
  :depends-on ("budget"
               "fiveam")
  :serial t
  :components ((:file "test/budget")
               (:file "test/domain")
               (:file "test/charts")
               (:file "test/routes")))
