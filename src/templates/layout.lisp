(in-package :budget)

;;; =====================================================================
;;; layout.lisp — the shell every page sits in.
;;;
;;; The whole app is server-rendered HTML with zero JavaScript, so the
;;; shell carries the entire chrome: the nav tabs on top (the
;;; prototype's own note, p.1), the PRG error banner, the stylesheet
;;; link, and the logout form. Pages hand a pre-rendered content
;;; string in; the shell splices it raw. Content fragments render in
;;; their own with-html-output-to-string — cl-who's htm/str/esc are
;;; macrolets and do not cross function boundaries, which is exactly
;;; why every template function owns its own output context.
;;; =====================================================================

(defparameter +error-messages+
  '(("payday" . "that paycheck was refused — nothing was written; see the server log")
    ("amount" . "the amount is not a dollar amount")
    ("date" . "the date is not shaped YYYY-MM-DD")
    ("timeframe" . "unknown timeframe")
    ("name" . "a name is required")
    ("not-yours" . "that row is not yours")
    ("gone" . "that row is gone")
    ("has-history" . "that income source has paid before — history is sacred, it stays")
    ("budget-ended" . "that budget is gone or has ended")
    ("refused" . "the ledger refused that — see the server log"))
  "PRG error codes to the sentence the page says back. A route that
refuses a POST redirects here with a code; an unknown code falls back
to a generic refusal — never a blank page, never a 500.")

(defparameter +nav-links+
  '((:home . ("home" . "/"))
    (:expense . ("enter expense" . "/expense"))
    (:payday . ("pay day!!" . "/payday"))
    (:history . ("history" . "/history"))
    (:funds . ("funds" . "/funds"))
    (:budget . ("budget" . "/budgets")))
  "The nav tabs, on top. The car is the :active value a route passes;
the cdr is (label . path). Every entry is a plain link — zero JS.")

(defun error-message-for (code)
  "The sentence for a PRG error code CODE, or NIL when there is no
error to show. An unknown code gets a generic refusal: the page must
never silently swallow a refusal."
  (when (and code (plusp (length code)))
    (or (cdr (assoc code +error-messages+ :test #'string=))
        "something was refused")))

(defun render-page (title content &key error-code active user-name (nav-p t))
  "The full HTML page: TITLE in the tab, CONTENT (a pre-rendered
fragment string) in the body, plus the nav, the error banner for
ERROR-CODE, and the logout form. Auth pages pass :nav-p nil — there
is no session to log out of yet."
  (with-html-output-to-string (s)
    (str "<!DOCTYPE html>")
    (:html
     (:head
      (:meta :charset "utf-8")
      (:meta :name "viewport" :content "width=device-width, initial-scale=1")
      (:title (str title))
      ;; The one static asset. No .js files exist in this repo, and
      ;; none ever will (Decision 8).
      (:link :rel "stylesheet" :href "/static/style.css"))
     (:body
      (when nav-p
        (htm
         (:header :class "site"
                  (:a :class "brand" :href "/" (str "budget"))
                  (:nav
                   (dolist (pair +nav-links+)
                     (htm
                      ;; href is a pure form — cl-who attribute values
                      ;; must not be str/esc, whose side effects write
                      ;; to the stream at the wrong position.
                      (:a :href (cddr pair)
                          :class (when (eql (car pair) active) "active")
                          (str (cadr pair))))))
                  (:span :class "who"
                         (when user-name
                           (htm (str "as ") (esc user-name)))
                         (:form :method "post" :action "/logout"
                                (:button :type "submit" :class "small"
                                         (str "log out")))))))
      (:main :class (when (null nav-p) "auth")
             (when error-code
               (htm
                (let ((message (error-message-for error-code)))
                  (when message
                    (htm (:p :class "error-banner" (str message)))))))
             (str content))))))
