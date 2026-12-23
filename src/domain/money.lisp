(in-package :budget)

;;; =====================================================================
;;; money.lisp — dollars in, dollars out, cents everywhere between.
;;;
;;; The database stores integer cents and the domain never leaves them.
;;; The browser speaks dollars, so the boundary needs a translator on
;;; each side. Both directions are pure, and both are tested: no money
;;; function ships untested.
;;;
;;; The parser is integer string arithmetic ON PURPOSE. This SBCL's
;;; reader turns a decimal literal into a float, and a float opinion
;;; of what 12.34 means is exactly the rounding surprise integer cents
;;; exist to prevent. So: validate the characters, split on the dot,
;;; scale with integers, round the leftovers half-up. The reader never
;;; touches money.
;;; =====================================================================

(defun dollar-string-body-p (body)
  "T when BODY — a dollar string stripped of its sign and dollar sign
— is digits with at most one dot, and is not a lone dot. A leading
decimal with digits after it, and a trailing dot with digits before
it, are fine; a lone dot, two dots, and letters are not."
  (and (plusp (length body))
       (<= (count #\. body :test #'char=) 1)
       (every (lambda (c) (or (digit-char-p c) (char= c #\.))) body)
       (or (null (position #\. body))
           (plusp (length (subseq body 0 (position #\. body))))
           (plusp (length (subseq body (1+ (position #\. body))))))))

(defun parse-dollars-to-cents (s)
  "Translate a user-typed dollar string into integer cents. Accepts
an optional leading sign, an optional leading dollar sign after the
sign (so the round trip with format-dollars reads its own output
back), thousands commas, and any number of decimal digits. Beyond the
second decimal the remainder rounds half-up away from zero (commercial
rounding; rescale amounts are never negative, so the two conventions
never disagree where it matters). Signals on anything that is not a
dollar amount."
  (let* ((text (string-trim '(#\Space #\Tab #\Newline #\Return)
                            (remove #\, (string s))))
         (negative (and (plusp (length text)) (char= (char text 0) #\-)))
         (body (if (and (plusp (length text))
                        (or (char= (char text 0) #\+)
                            (char= (char text 0) #\-)))
                   (subseq text 1)
                   text)))
    (when (and (plusp (length body)) (char= (char body 0) #\$))
      (setf body (subseq body 1)))
    (unless (dollar-string-body-p body)
      (error "~S is not a dollar amount" s))
    (let* ((dot (position #\. body))
           (whole (if dot (subseq body 0 dot) body))
           (frac (when dot (subseq body (1+ dot)))))
      (let* ((whole-part (if (zerop (length whole)) 0 (parse-integer whole)))
             (whole-cents (* whole-part 100))
             ;; Pad the fraction to at least two digits; a null frac
             ;; means no dot, an empty one a trailing dot — both are
             ;; whole dollars. Digits past the second round half-up on
             ;; the first being >= 5 (0.4999 is under half, 0.5 is at
             ;; half — the first digit decides).
             (padded (cond ((or (null frac) (zerop (length frac))) "00")
                           ((= 1 (length frac)) (format nil "~A0" frac))
                           (t frac)))
             (base-cents (parse-integer (subseq padded 0 2)))
             (extra (subseq padded 2))
             (round-up (and (plusp (length extra))
                            (>= (digit-char-p (char extra 0)) 5)))
             (magnitude (+ whole-cents base-cents (if round-up 1 0))))
        (if negative (- magnitude) magnitude)))))

(defun format-dollars (cents)
  "Integer cents to the string a human reads: 1234 becomes $12.34,
-1234 becomes -$12.34, 5 becomes $0.05, 0 becomes $0.00. Integer
arithmetic only — the display layer never meets a float either."
  (let ((negative (< cents 0))
        (magnitude (abs cents)))
    (format nil "~A$~D.~2,'0D"
            (if negative "-" "")
            (floor magnitude 100)
            (mod magnitude 100))))
