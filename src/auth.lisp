(in-package :budget)

;;; =====================================================================
;;; auth.lisp — PBKDF2-SHA256 password hashing and the users table.
;;;
;;; The old schema's password column was... just text. Here: one
;;; pw_hash column holding ironclad's combined string — salt, iteration
;;; count, and digest in one ASCII blob — checked in constant time.
;;; =====================================================================

(defparameter *pbkdf2-iterations* 300000
  "PBKDF2-SHA256 rounds per password hash. Benchmarked on this box:
~0.8s — past the old 100k guidance, under a second of login patience.
ironclad is pure Lisp, so the hardware sets the cost; tune here if the
laptop changes. Tests bind this down to keep the suite quick.")

(defun password-bytes (password)
  "The password as UTF-8 bytes — ironclad takes byte vectors, not
strings."
  (flexi-streams:string-to-octets password :external-format :utf-8))

(defun hash-password (password)
  "PBKDF2-SHA256 with a fresh random salt every call. The combined
string carries the salt and iteration count, so one column holds
everything. The digest is passed as a keyword: a quoted symbol read
in this package would be a foreign SHA256 that ironclad's
massage-symbol rejects."
  (ironclad:pbkdf2-hash-password-to-combined-string
   (password-bytes password)
   :digest :sha256
   :iterations *pbkdf2-iterations*))

(defun verify-password (password combined)
  "Constant-time check of PASSWORD against the stored combined string."
  (ironclad:pbkdf2-check-password (password-bytes password) combined))

;;; ---------------------------------------------------------------------
;;; The users table. Single user, single machine — registration is
;;; open only while the table is empty, closed forever after.
;;; ---------------------------------------------------------------------

(defun user-count ()
  (with-db (d)
    (first (first (sqlite:execute-to-list d "SELECT count(*) FROM users")))))

(defun find-user-by-name (name)
  "The user row (id name pw_hash), or NIL."
  (with-db (d)
    (first (sqlite:execute-to-list
            d "SELECT id, name, pw_hash FROM users WHERE name = ?" name))))

(defun create-user! (name password)
  "Insert the user and answer with the new row id. The default/surplus
budget columns stay NULL — budgets come later, and the circular
reference is closed with an UPDATE then, the SQLite way (no
deferrable-FK cleverness)."
  (with-db (d)
    (sqlite:execute-non-query
     d "INSERT INTO users (name, pw_hash) VALUES (?, ?)"
     name (hash-password password))
    (first (first (sqlite:execute-to-list d "SELECT last_insert_rowid()")))))

(defun authenticate (name password)
  "The user row if name and password check out; NIL otherwise. One
query, one constant-time verify, no timing oracle worth the name."
  (let ((user (find-user-by-name name)))
    (when (and user (verify-password password (third user)))
      user)))
