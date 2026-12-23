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

(defun days-from-civil (y m d)
  "Days from the Unix epoch (1970-01-01) to Y-M-D in the proleptic
Gregorian calendar. Howard Hinnant's civil-calendar algorithm,
transcribed with CL's floor division: pure calendar arithmetic — no
universal time, no timezone, no DST — valid for any year and any
shift. Step 7's chart windows and the cumulative series live on
this. (encode-universal-time will NOT do: this SBCL type-checks its
day argument as (INTEGER 1 31) instead of normalizing, so a 90-day
window shift blows up on the day component.)"
  (let* ((yy (if (<= m 2) (1- y) y))
         (era (floor yy 400))
         (yoe (- yy (* era 400)))                    ; [0, 399]
         (mp (if (> m 2) (- m 3) (+ m 9)))           ; [0, 11], March = 0
         (doy (+ (floor (+ (* 153 mp) 2) 5) (1- d))) ; [0, 365]
         (doe (+ (* 365 yoe) (floor yoe 4) (- (floor yoe 100)) doy)))
    (- (+ (* era 146097) doe) 719468)))

(defun civil-from-days (z)
  "VALUES YEAR MONTH DAY: the inverse of days-from-civil."
  (let* ((z (+ z 719468))
         (era (floor z 146097))
         (doe (- z (* era 146097)))                  ; [0, 146096]
         (yoe (floor (- (+ doe (floor doe 36524))
                        (+ (floor doe 1460) (floor doe 146096)))
                      365))
         (yy (+ yoe (* era 400)))
         (doy (- doe (+ (* 365 yoe) (floor yoe 4) (- (floor yoe 100)))))
         (mp (floor (+ (* 5 doy) 2) 153))            ; [0, 11]
         (d (- (+ doy 1) (floor (+ (* 153 mp) 2) 5)))
         (m (+ mp (if (< mp 10) 3 -9)))              ; [1, 12]
         (y (if (<= m 2) (1+ yy) yy)))
    (values y m d)))

(defun iso-shift-days (iso n)
  "The ISO date N days from ISO: positive N moves forward, negative
backward (\"2026-01-01\" minus one day is \"2025-12-31\"). Calendar-
correct across month and year edges and leap days without this file
ever knowing how big a month is — it is pure integer arithmetic on
the civil calendar, so there is no universal time, no timezone, and
no DST to trip over. Step 7's chart windows live on this."
  (unless (iso-date-p iso)
    (error "~S is not an ISO date" iso))
  (let ((year (parse-integer iso :start 0 :end 4))
        (month (parse-integer iso :start 5 :end 7))
        (day (parse-integer iso :start 8 :end 10)))
    (multiple-value-bind (yy mm dd)
        (civil-from-days (+ (days-from-civil year month day) n))
      (format nil "~4,'0D-~2,'0D-~2,'0D" yy mm dd))))
