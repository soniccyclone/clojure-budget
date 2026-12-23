(in-package :budget)

;;; =====================================================================
;;; dates.lisp — the calendar the ledger sorts on.
;;;
;;; Dates live as ISO-8601 TEXT (see schema.sql): SQLite compares and
;;; sorts them lexicographically, which is exactly right for
;;; YYYY-MM-DD and all a ledger needs. "Today" is the machine's local
;;; today, not UTC's: local-time's today is UTC-midnight-based and
;;; would flip the date at 6pm Central. decode-universal-time
;;; consults the OS zone; that is the whole trick.
;;; =====================================================================

(defun today-iso ()
  "Today's date as YYYY-MM-DD in the machine's local timezone."
  (multiple-value-bind (second minute hour date month year)
      (decode-universal-time (get-universal-time))
    (declare (ignore second minute hour))
    (format nil "~4,'0D-~2,'0D-~2,'0D" year month date)))

(defun iso-date-p (s)
  "The shape the ledger sorts on: YYYY-MM-DD. The schema stores dates
as TEXT and promises SQLite's date functions compare them correctly —
garbage in the column breaks that promise, so the writers check."
  (and (stringp s)
       (= 10 (length s))
       (char= #\- (char s 4))
       (char= #\- (char s 7))
       (loop for i in '(0 1 2 3 5 6 8 9)
             always (digit-char-p (char s i)))))
