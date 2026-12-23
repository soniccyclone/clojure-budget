(in-package :budget)

;;; =====================================================================
;;; web.lisp — a hunchentoot acceptor bridged straight into a ningle app.
;;;
;;; Why hand-rolled: Quicklisp's clack-handler-hunchentoot is stale (it
;;; predates current lack), so rather than drag clack in we build the
;;; lack env plist hunchentoot hands us and call ningle directly. Ningle
;;; is a plain lack component: (lack.component:call app env) answers
;;; (status headers body), and we write that back through hunchentoot's
;;; reply setters. Fewer moving parts than a middleware stack, and the
;;; whole request path is about a hundred lines of stuff you can read.
;;; =====================================================================

;;; ---------------------------------------------------------------------
;;; Sessions. An in-memory hash of sid -> session, nothing fancier.
;;; A restart means logging in again; that is the deal for a single-user
;;; app on a plugged-in laptop, and the README will say so.
;;; ---------------------------------------------------------------------

(defparameter *session-cookie-name* "budget-session")

(defparameter *sessions* (make-hash-table :test 'equal))
(defparameter *sessions-lock* (bt:make-lock "budget-sessions"))

(defun make-session-id ()
  "32 hex characters drawn from the OS PRNG."
  (format nil "~{~2,'0x~}" (coerce (ironclad:random-data 16) 'list)))

(defun session-lookup (sid)
  (when (and sid (plusp (length sid)))
    (bt:with-lock-held (*sessions-lock*)
      (gethash sid *sessions*))))

(defun session-create ()
  "Make a fresh empty session. Returns sid and the session hash-table."
  (let ((sid (make-session-id))
        (session (make-hash-table :test 'equal)))
    (bt:with-lock-held (*sessions-lock*)
      (setf (gethash sid *sessions*) session))
    (values sid session)))

(defun session-destroy (sid)
  (when sid
    (bt:with-lock-held (*sessions-lock*)
      (remhash sid *sessions*))))

;;; ---------------------------------------------------------------------
;;; Cookie queue. Routes never touch hunchentoot directly — they queue
;;; cookie intents here, and the bridge applies them after ningle has
;;; run. That keeps the routes lack-pure (and unit-testable without a
;;; socket): the bridge binds these fresh for every request.
;;; ---------------------------------------------------------------------

(defparameter *current-sid* nil
  "The session id of the request being served, bound by the bridge.
Logout needs it to destroy the right session.")

(defparameter *outgoing-cookies* nil
  "Cookie intents queued by routes this request.")

(defun set-session-cookie! (sid)
  (push (list :sid sid) *outgoing-cookies*))

(defun clear-session-cookie! ()
  (push (list :clear t) *outgoing-cookies*))

(defun perform-logout! ()
  "Destroy the current session and queue its deletion. Max-age 0 plus
an empty value: the browser drops it either way."
  (when *current-sid*
    (session-destroy *current-sid*))
  (clear-session-cookie!))

(defun apply-outgoing-cookies ()
  (dolist (item (nreverse *outgoing-cookies*))
    (if (getf item :clear)
        (hunchentoot:set-cookie *session-cookie-name*
                                :value "" :path "/" :max-age 0
                                :http-only t :same-site "Lax")
        (hunchentoot:set-cookie *session-cookie-name*
                                :value (getf item :sid) :path "/"
                                :http-only t :same-site "Lax"))))

;;; ---------------------------------------------------------------------
;;; The ningle app.
;;; ---------------------------------------------------------------------

(defparameter *app* (make-instance 'ningle:<app>))

(setf (ningle:route *app* "/healthz")
      (lambda (params)
        (declare (ignore params))
        "ok"))

;;; ---------------------------------------------------------------------
;;; Route helpers.
;;; ---------------------------------------------------------------------

(defun redirect (url)
  "A ningle response triple: 302 with a Location header. Note the
list — writing (302 ...) would be a function call, and ningle would
die on it."
  (list 302 (list :location url) nil))

(defun param (name params)
  "The value of the query/body parameter NAME, or NIL. Path captures
ride in the same alist as keyword pairs — ignore those here; form
fields are always strings."
  (let ((pair (find-if (lambda (pair)
                         (and (stringp (car pair)) (string= name (car pair))))
                       params)))
    (when pair (cdr pair))))

(defparameter +whitespace-chars+
  #( #\Space #\Tab #\Newline #\Return #\Page )
  "Whitespace as character literals. String escapes for these are a
trap: the reader does not turn them into control characters, so a
tab escape would silently match the letter t instead of a tab.")

(defun blank-string-p (s)
  "T when S is NIL or nothing but whitespace."
  (or (null s)
      (every (lambda (c) (find c +whitespace-chars+)) s)))

(defun logged-in-p ()
  "The user id of the current request's session, or NIL. The bridge
puts the session hash-table into the lack env at :lack.session;
ningle binds it as *session*."
  (let ((session ningle:*session*))
    (and (hash-table-p session) (gethash "user-id" session))))

;;; ---------------------------------------------------------------------
;;; Auth routes: register, login, logout — and a placeholder home that
;;; step 6 replaces with the real one. The gate in the dispatcher below
;;; lets through only these (plus /healthz) without a session.
;;; ---------------------------------------------------------------------

(defun render-login-page (error-p register-open-p)
  (with-html-output-to-string (s)
    (str "<!DOCTYPE html>")
    (:html
     (:head
      (:meta :charset "utf-8")
      (:title "log in — budget"))
     (:body
      (:h1 "log in")
      ;; cl-who inserts non-tag lists as raw Lisp forms, so conditional
      ;; HTML must be wrapped in htm or its children become function
      ;; calls on keywords. Learned the hard way: 500 on /login.
      (when error-p
        (htm (:p :class "error" (str "wrong name or password"))))
      (:form :method "post" :action "/login"
             (:p (:label "name " (:input :type "text" :name "name")))
             (:p (:label "password " (:input :type "password" :name "password")))
             (:p (:button :type "submit" "log in")))
      (when register-open-p
        (htm (:p (:a :href "/register" "no account yet? register"))))))))

(defun render-register-page (error-p)
  (with-html-output-to-string (s)
    (str "<!DOCTYPE html>")
    (:html
     (:head
      (:meta :charset "utf-8")
      (:title "register — budget"))
     (:body
      (:h1 "register")
      (when error-p
        (htm (:p :class "error" (str "name and password are both required"))))
      (:form :method "post" :action "/register"
             (:p (:label "name " (:input :type "text" :name "name")))
             (:p (:label "password " (:input :type "password" :name "password")))
             (:p (:button :type "submit" "register")))
      (:p (:a :href "/login" "already registered? log in"))))))

(setf (ningle:route *app* "/register")
      (lambda (params)
        (cond
          ;; Single-user app: once a user exists, registration is
          ;; closed forever. The redirect is honest, not a 403.
          ((plusp (user-count))
           (redirect "/login"))
          (t
           ;; Read ?error=1 — the POST's PRG redirect is pointless if
           ;; the page it lands on ignores the query string.
           (render-register-page (param "error" params))))))

(setf (ningle:route *app* "/register" :method :post)
      (lambda (params)
        (let ((name (param "name" params))
              (password (param "password" params)))
          (cond
            ((plusp (user-count))
             (redirect "/login"))
            ((or (blank-string-p name) (blank-string-p password))
             (redirect "/register?error=1"))
            (t
             ;; Register and log in in one breath: create the user,
             ;; open a session holding who they are, queue the cookie,
             ;; and point straight at home.
             (let ((id (create-user! name password)))
               (multiple-value-bind (sid session) (session-create)
                 (setf (gethash "user-id" session) id
                       (gethash "user-name" session) name)
                 (set-session-cookie! sid)
                 (redirect "/"))))))))

(setf (ningle:route *app* "/login")
      (lambda (params)
        (if (logged-in-p)
            (redirect "/")
            (render-login-page (param "error" params)
                               (zerop (user-count))))))

(setf (ningle:route *app* "/login" :method :post)
      (lambda (params)
        (let ((name (param "name" params))
              (password (param "password" params)))
          (let ((user (authenticate name password)))
            (if user
                (multiple-value-bind (sid session) (session-create)
                  (setf (gethash "user-id" session) (first user)
                        (gethash "user-name" session) (second user))
                  (set-session-cookie! sid)
                  (redirect "/"))
                (redirect "/login?error=1"))))))

(setf (ningle:route *app* "/logout" :method :post)
      (lambda (params)
        (declare (ignore params))
        (perform-logout!)
        (redirect "/login")))

(setf (ningle:route *app* "/payday" :method :post)
      (lambda (params)
        (let ((user-id (logged-in-p)))
          (if (null user-id)
              ;; the dispatcher's gate catches this first; the route
              ;; defends itself anyway
              (redirect "/login")
              (let ((source-id (param "income-source-id" params))
                    (date (param "payday-date" params))
                    (note (param "note" params)))
                (handler-case
                    (progn
                      ;; The p.3 form: a source dropdown, a date field
                      ;; defaulting to today, an optional note. Garbage
                      ;; in any field is a refusal, not a 500.
                      (process-payday
                       user-id
                       (parse-integer source-id)
                       :payday-date (if (blank-string-p date) nil date)
                       :note (if (blank-string-p note) nil note))
                      (redirect "/"))
                  (error (c)
                    ;; PRG: a refusal bounces home with a marker the
                    ;; real home page (step 6) will surface. The cause
                    ;; goes to the server log, where causes belong.
                    (format *error-output* "~&budget: payday refused: ~A~%" c)
                    (force-output *error-output*)
                    (redirect "/?error=payday"))))))))

(setf (ningle:route *app* "/")
      (lambda (params)
        (declare (ignore params))
        (let ((session ningle:*session*))
          (if (and (hash-table-p session) (gethash "user-name" session))
              ;; Placeholder home: step 6 replaces this with the real
              ;; leftover-and-chart page. It exists so the auth loop is
              ;; walkable end to end now.
              (with-html-output-to-string (s)
                (str "<!DOCTYPE html>")
                (:html
                 (:head
                  (:meta :charset "utf-8")
                  (:title "budget"))
                 (:body
                  (:h1 "budget")
                  (:p "logged in as " (:strong (esc (gethash "user-name" session))))
                  (:p "placeholder home — the real one lands in step 6.")
                  (:form :method "post" :action "/logout"
                         (:button :type "submit" "log out")))))
              (redirect "/login")))))

;;; ---------------------------------------------------------------------
;;; The bridge.
;;; ---------------------------------------------------------------------

(defun http-method-keyword (method-string)
  "Map an HTTP method string onto the keyword ningle dispatches on.
Unknown methods answer NIL, which matches no route — a 404, honestly
earned."
  (find (string-upcase method-string)
        '(:get :post :put :delete :head :options :patch)
        :test #'string=
        :key #'symbol-name))

(defun headers-hash (request)
  "Hunchentoot's header alist as the case-insensitive hash-table lack
expects. HTTP header names are case-insensitive; lack looks them up
lowercased, so we lowercase the keys."
  (let ((table (make-hash-table :test 'equal)))
    (dolist (pair (hunchentoot:headers-in request))
      (setf (gethash (string-downcase (car pair)) table) (cdr pair)))
    table))

(defun make-lack-env (request session)
  "The lack env plist ningle expects, built from a hunchentoot request.
Query and body parameters are pre-parsed here (hunchentoot already did
the work), so lack never touches the raw body stream. The session
rides in under :lack.session, where ningle's context picks it up as
*session*."
  (list :request-method (http-method-keyword (hunchentoot:request-method request))
        :script-name ""
        :path-info (hunchentoot:script-name request)
        :query-string (hunchentoot:query-string request)
        :server-name (or (hunchentoot:header-in "host" request) "localhost")
        :server-port (hunchentoot:local-port request)
        ;; hunchentoot 1.3.x speaks HTTP/1.1 and nothing else, and this
        ;; app never terminates TLS — it lives on a tailnet.
        :server-protocol :http/1.1
        :url-scheme :http
        :remote-addr (hunchentoot:remote-addr request)
        :remote-port (hunchentoot:remote-port request)
        :headers (headers-hash request)
        :query-parameters (hunchentoot:get-parameters request)
        :body-parameters (hunchentoot:post-parameters request)
        :cookies (hunchentoot:cookies-in request)
        :lack.session session))

(defun render-lack-body (body)
  "Flatten a lack body — NIL, a string, or a list of chunks — into the
string hunchentoot wants. ningle's 404 path hands us (NIL); ~@[ keeps
that from rendering as the string \"NIL\"."
  (cond
    ((null body) "")
    ((stringp body) body)
    (t (format nil "~{~@[~a~]~}" body))))

(defun write-lack-response (result)
  "Apply a (status headers body) triple to hunchentoot's reply and
return the body string for the dispatch method to hand back. Empty
bodies answer \"\" — returning NIL would make hunchentoot emit a
status-message body, which is rude on a 302."
  (destructuring-bind (status &optional (headers nil headers-p) (body nil body-p))
      result
    (declare (ignore headers-p body-p))
    (setf (hunchentoot:return-code*) status)
    ;; lack's headers are a plist — (:location "/login") — not a list
    ;; of pairs. Walk it two at a time; header-out takes the keyword.
    (when headers-p
      (loop for (key value) on headers by #'cddr
            do (setf (hunchentoot:header-out key) value)))
    (render-lack-body body)))

(defclass budget-acceptor (hunchentoot:acceptor) ())

(defparameter *public-paths* '("/healthz" "/login" "/register")
  "Paths reachable without a session. The plan says it plainly:
everything except register/login requires a session. Exact matches
only — no prefix games.")

(defun path-is-public-p (path)
  (member path *public-paths* :test #'string=))

(defmethod hunchentoot:acceptor-dispatch-request ((acceptor budget-acceptor) request)
  ;; Step 6 will serve /static/style.css here via handle-static-file.
  ;; For now every request goes through the gate, then to ningle.
  (let* ((sid (hunchentoot:cookie-in *session-cookie-name* request))
         (session (session-lookup sid))
         (path (hunchentoot:script-name request)))
    (if (and (null session) (not (path-is-public-p path)))
        ;; The gate: no session, private path. A 302 to the page that
        ;; explains what happened — no dead ends, no JavaScript.
        (progn
          (setf (hunchentoot:return-code*) 302
                (hunchentoot:header-out :location) "/login")
          "")
        (let ((*current-sid* sid)
              (*outgoing-cookies* '()))
          (handler-case
              (let ((result (lack.component:call *app* (make-lack-env request session))))
                (apply-outgoing-cookies)
                (write-lack-response result))
            (error (c)
              (format *error-output* "~&budget: ~A on ~A~%" c (hunchentoot:script-name request))
              (force-output *error-output*)
              (setf (hunchentoot:return-code*) 500)
              "internal error — see the server log"))))))

;;; ---------------------------------------------------------------------
;;; Server lifecycle.
;;; ---------------------------------------------------------------------

(defparameter *server* nil)

(defun start-server (&key (port 4242))
  "Start the acceptor. Binds 127.0.0.1 unless BUDGET_ADDRESS says
otherwise — the app is for one human on one machine, so it does not
need to listen on every interface by default."
  (when *server*
    (error "budget server already running"))
  (let ((address (or (sb-ext:posix-getenv "BUDGET_ADDRESS") "127.0.0.1")))
    (setf *server* (make-instance 'budget-acceptor :port port :address address))
    (hunchentoot:start *server*)
    *server*))

(defun stop-server ()
  (when *server*
    (hunchentoot:stop *server*)
    (setf *server* nil)
    t))
