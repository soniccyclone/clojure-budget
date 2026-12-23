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
;;; The ningle app.
;;; ---------------------------------------------------------------------

(defparameter *app* (make-instance 'ningle:<app>))

(setf (ningle:route *app* "/healthz")
      (lambda (params)
        (declare (ignore params))
        "ok"))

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
    (when headers-p
      (dolist (pair headers)
        (setf (hunchentoot:header-out (car pair)) (cdr pair))))
    (render-lack-body body)))

(defclass budget-acceptor (hunchentoot:acceptor) ())

(defmethod hunchentoot:acceptor-dispatch-request ((acceptor budget-acceptor) request)
  ;; Step 6 will serve /static/style.css here via handle-static-file.
  ;; For now every request goes to ningle.
  (let* ((sid (hunchentoot:cookie-in *session-cookie-name* request))
         (session (session-lookup sid)))
    (handler-case
        (write-lack-response
          (lack.component:call *app* (make-lack-env request session)))
      (error (c)
        (format *error-output* "~&budget: ~A on ~A~%" c (hunchentoot:script-name request))
        (force-output *error-output*)
        (setf (hunchentoot:return-code*) 500)
        "internal error — see the server log"))))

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
