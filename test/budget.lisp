(defpackage :budget.test
  (:use :cl
        :fiveam)
  (:import-from :budget
                :*app*))
(in-package :budget.test)

(def-suite :budget
  :description "The budget app's test suite. No money function ships untested.")

(in-suite :budget)

(defun test-env (path &key (method :get)
                           (query-parameters nil)
                           (body-parameters nil)
                           (cookies nil))
  "A minimal lack env for calling the ningle app directly, without a
socket. This is the shape ningle, myway, and lack.request actually
read — the same keys src/web.lisp's bridge fills from hunchentoot."
  (list :request-method method
        :script-name ""
        :path-info path
        :query-string nil
        :server-name "localhost"
        :server-port 4242
        :server-protocol :http/1.1
        :url-scheme :http
        :remote-addr "127.0.0.1"
        :remote-port 55555
        :headers (make-hash-table :test 'equal)
        :query-parameters query-parameters
        :body-parameters body-parameters
        :cookies cookies
        :lack.session nil))

(test healthz-answers-ok
  "The plan's step-1 done criterion, minus the socket: the app answers
/healthz with 200 and \"ok\"."
  (let ((result (lack.component:call *app* (test-env "/healthz"))))
    (is (= 200 (first result)))
    (is (equal '("ok") (third result)))))

(test unknown-paths-404
  (let ((result (lack.component:call *app* (test-env "/no-such-thing"))))
    (is (= 404 (first result)))))

(test session-ids-are-unique-hex
  (let ((ids (loop repeat 256 collect (budget::make-session-id))))
    (is (= 256 (length (remove-duplicates ids :test #'string=))))
    (is (every (lambda (id)
                 (and (= 32 (length id))
                      (every (lambda (c) (find (char-upcase c) "0123456789ABCDEF" :test #'char=)) id)))
               ids))))

(test render-lack-body-flattens-every-shape
  "The bridge hands hunchentoot a string, whatever lack handed us.
Pin the shapes, including ningle's (NIL) 404 body — it must render
as nothing, not the string \"NIL\"."
  (is (string= "" (budget::render-lack-body nil)))
  (is (string= "ok" (budget::render-lack-body "ok")))
  (is (string= "" (budget::render-lack-body '(nil))))
  (is (string= "ab" (budget::render-lack-body '("a" "b")))))

(test session-create-lookup-destroy-roundtrips
  "Sessions live in a hash keyed by sid; create must be findable and
destroy must actually remove."
  (let ((sid (budget::session-create)))
    (is (hash-table-p (budget::session-lookup sid)))
    (budget::session-destroy sid)
    (is (null (budget::session-lookup sid)))))
