(in-package :budget.test)

(in-suite :budget)

;;; =====================================================================
;;; Step 7 of the plan: the charts. "No money function ships
;;; untested" extends to every pixel of arithmetic here: the calendar
;;; shift, the cumulative carry-forward, the pie trig, the largest-
;;; remainder percentages, and the two rendered charts against a real
;;; ledger. The SVG-escaping discipline (names only in the HTML
;;; legend, cl-who-escaped) is pinned too.
;;; =====================================================================

;;; ---------------------------------------------------------------------
;;; Calendar: the chart windows live on iso-shift-days.
;;; ---------------------------------------------------------------------

(test iso-shift-days-crosses-month-and-year-edges
  "The window math has to be calendar-correct without ever knowing
how big a month is: month ends, year ends, leap day."
  (is (string= "2026-01-01" (budget::iso-shift-days "2026-01-02" -1)))
  (is (string= "2025-12-31" (budget::iso-shift-days "2026-01-01" -1)))
  (is (string= "2026-12-31" (budget::iso-shift-days "2026-12-30" 1)))
  (is (string= "2027-01-01" (budget::iso-shift-days "2026-12-31" 1)))
  ;; 2026 is not a leap year; March 1 minus one day is Feb 28.
  (is (string= "2026-02-28" (budget::iso-shift-days "2026-03-01" -1)))
  ;; 2024 is: Feb 29 exists.
  (is (string= "2024-02-29" (budget::iso-shift-days "2024-03-01" -1)))
  ;; zero shifts to itself
  (is (string= "2026-06-15" (budget::iso-shift-days "2026-06-15" 0)))
  ;; garbage in is loud, not silent
  (signals error (budget::iso-shift-days "not a date" 1)))

;;; ---------------------------------------------------------------------
;;; Pure series arithmetic.
;;; ---------------------------------------------------------------------

(test cumulative-window-carries-forward
  "The stock-style line: only days with spend appear in the ledger
query, but the chart needs a point per day. Empty days carry the
running total forward."
  (let ((series (budget::cumulative-window
                 '(("2026-12-20" . 300) ("2026-12-22" . 200))
                 "2026-12-20" 4)))
    (is (= 4 (length series)))
    (is (equal '(("2026-12-20" . 300)
                 ("2026-12-21" . 300)
                 ("2026-12-22" . 500)
                 ("2026-12-23" . 500))
               series))))

(test cumulative-window-empty-is-flat-zero
  "No spend in the window is a flat zero line, never an error."
  (is (equal '(("2026-12-20" . 0) ("2026-12-21" . 0) ("2026-12-22" . 0))
             (budget::cumulative-window nil "2026-12-20" 3))))

(test truncate-at-deletion-ends-the-line
  "p.7: an ended budget's line ends on the day it was deleted. Points
after the stamp are dropped; the stamp day itself stays."
  (let ((series '(("2026-12-01" . 0)
                  ("2026-12-02" . 500)
                  ("2026-12-03" . 500)
                  ("2026-12-04" . 900))))
    (is (equal series (budget::truncate-at-deletion series nil)))
    (let ((truncated (budget::truncate-at-deletion series "2026-12-02")))
      (is (= 2 (length truncated)))
      (is (equal '("2026-12-02" . 500) (car (last truncated)))))))

(test scale-fraction-clamps-and-survives-zero-max
  "A nonpositive max maps everything to zero — an empty chart is
flat, never a division by zero."
  (is (= 0.5 (budget::scale-fraction 50 100)))
  (is (= 1.0 (budget::scale-fraction 200 100)))
  (is (= 0.0 (budget::scale-fraction -5 100)))
  (is (= 0.0 (budget::scale-fraction 5 0))))

(test line-points-inverts-y-and-honors-slots
  "Y is inverted (max at top, zero at bottom) and a truncated series
still spaces against the full window — the line stops early instead
of compressing to fit."
  ;; full window: 0 at bottom-left, max at top-right
  (is (string= "0,100 100,0"
               (budget::line-points '(0 100) 0 0 100 100 100)))
  ;; slots=4 with two values: the second point lands at x=33, not 100
  (is (string= "0,100 33,0"
               (budget::line-points '(0 100) 0 0 100 100 100 :slots 4)))
  ;; empty series is an empty string, not a crash
  (is (string= "" (budget::line-points nil 0 0 100 100 100))))

;;; ---------------------------------------------------------------------
;;; Pie trig.
;;; ---------------------------------------------------------------------

(test pie-point-is-clockwise-from-top
  "Angle 0 is 12 o'clock (straight up, negative y in SVG's
downward-y space); pi/2 is 3 o'clock."
  (multiple-value-bind (x y) (budget::pie-point 0 0 1 0)
    (is (< (abs x) 1e-9))
    (is (< (abs (+ y 1)) 1e-9)))
  (multiple-value-bind (x y) (budget::pie-point 0 0 1 (/ pi 2))
    (is (< (abs (- x 1)) 1e-9))
    (is (< (abs y) 1e-9))))

(test pie-slice-path-flags-and-full-circle
  "A quadrant is a small arc; a 300-degree slice sets the
large-arc flag; a whole pie is TWO half arcs, because one arc whose
endpoints coincide draws nothing."
  ;; quadrant: center -> top -> arc to 3 o'clock, large-arc 0
  (is (string= "M 0 0 L 0 -1 A 1 1 0 0 1 1 0 Z"
               (budget::pie-slice-path 0 0 1 0 (/ pi 2))))
  ;; 300 degrees: large-arc flag set
  (let ((path (budget::pie-slice-path 0 0 1 0 (* 5/3 pi))))
    (is (search "A 1 1 0 1 1" path)))
  ;; full circle: two half arcs, top -> bottom -> top
  (is (string= "M 0 -1 A 1 1 0 1 1 0 1 A 1 1 0 1 1 0 -1 Z"
               (budget::pie-slice-path 0 0 1 0 (* 2 pi)))))

(test percent-shares-sums-to-exactly-100
  "Largest remainder: 1/7, 2/7, 4/7 floor to 14/28/57 (99), and the
leftover point goes to the biggest remainder (2/7's .57), giving
14/29/57 — exactly 100."
  (is (equal '((0 . 14) (1 . 29) (2 . 57))
             (budget::percent-shares 7 '((0 . 1) (1 . 2) (2 . 4)))))
  ;; a zero total is all zeros, never a division by zero
  (is (equal '((0 . 0) (1 . 0)) (budget::percent-shares 0 '((0 . 5) (1 . 5))))))

;;; ---------------------------------------------------------------------
;;; Against a real ledger.
;;; ---------------------------------------------------------------------

(test spending-by-day-flips-signs-and-ignores-credits
  "The spending chart counts expenses only, positive: a payday credit
is not spending, and the stored negative flips to positive spend."
  (with-test-db ()
    (let ((user-id (fresh-test-user "chartest")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly")))
        (let ((today (budget::today-iso))
              (yesterday (budget::iso-shift-days (budget::today-iso) -1)))
          (budget::add-expense! budget-id 500 :tx-date today)
          (budget::add-expense! budget-id 200 :tx-date yesterday)
          (budget::add-credit! budget-id 20000 :tx-date today)
          (let ((by-day (budget::spending-by-day budget-id yesterday today)))
            (is (= 2 (length by-day)))
            ;; oldest first, spend positive, the credit gone
            (is (equal (cons yesterday 200) (first by-day)))
            (is (equal (cons today 500) (second by-day)))))))))

(test render-home-chart-embeds-viewbox-and-the-total
  "The home chart is inline SVG with viewBox's case intact (cl-who
would have lowercased it — that is why the tags are format-assembled)
and a caption naming the window's total."
  (with-test-db ()
    (let ((user-id (fresh-test-user "chartest")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly")))
        (let ((today (budget::today-iso)))
          (budget::add-expense! budget-id 500 :tx-date today)
          (budget::add-expense! budget-id 200
                                :tx-date (budget::iso-shift-days today -1))
          (budget::add-expense! budget-id 300
                                :tx-date (budget::iso-shift-days today -5)))
        (let ((html (budget::render-home-chart budget-id)))
          ;; viewBox survived with its camelCase intact
          (is (search "viewBox='0 0 640 240'" html))
          (is (search "<polyline" html))
          ;; 500+200+300 = 1000 cents = $10.00
          (is (search "$10.00 total" html))
          ;; and it is still zero JavaScript
          (is (null (search "<script" html))))))))

(test budget-chart-rows-truncates-an-ended-budget
  "p.7 end to end: a budget deleted mid-window keeps its line up to
the deletion day and no further. The spent total is the truncated
series' last point."
  (with-test-db ()
    (let ((user-id (fresh-test-user "chartest")))
      (let ((budget-id (budget::create-budget! user-id "food" 50000 "monthly")))
        ;; spend 20 days ago, then end the budget 10 days ago
        (budget::add-expense! budget-id 700
                              :tx-date (budget::iso-shift-days (budget::today-iso) -20))
        (budget::with-db (d)
          (sqlite:execute-non-query
           d "UPDATE budgets SET deleted_at = ? WHERE id = ?"
           (budget::iso-shift-days (budget::today-iso) -10) budget-id))
        (let* ((rows (budget::budget-chart-rows user-id budget::+funds-window-days+))
               (row (find budget-id rows :key (lambda (r) (getf r :id)))))
          (is-true row "the ended budget is still a row")
          ;; 90-day window truncated at day 80: points 0..79 stay
          (is (= 80 (length (getf row :series))))
          (is (= 700 (getf row :spent-cents)))
          (is (equal (budget::iso-shift-days (budget::today-iso) -10)
                     (car (car (last (getf row :series)))))))))))

(test render-funds-charts-escapes-names-and-draws-the-pie
  "Budget names live only in the HTML legend, where cl-who escapes
them — a name with an ampersand must come out &amp;, never raw. The
SVG splices raw, and the pie's percentages sum to 100."
  (with-test-db ()
    (let ((user-id (fresh-test-user "chartest")))
      (let ((a (budget::create-budget! user-id "Food & Deli" 50000 "monthly"))
            (b (budget::create-budget! user-id "Fun" 10000 "monthly")))
        (budget::add-expense! a 700 :tx-date (budget::today-iso))
        (budget::add-expense! b 300 :tx-date (budget::today-iso))
        (let* ((html (budget::render-funds-charts user-id))
               (shares (budget::budget-spend-shares
                        (budget::budget-chart-rows user-id
                                                   budget::+funds-window-days+))))
          ;; the ampersand is escaped in the legend, never raw
          (is (search "Food &amp; Deli" html))
          (is (null (search "Food & Deli" html)))
          ;; inline SVG, zero JS
          (is (search "<svg" html))
          (is (search "<polyline" html))
          (is (search "<path d=" html) "the pie drew slices")
          (is (null (search "<script" html)))
          ;; 700/1000 and 300/1000, summing to exactly 100
          (is (= 100 (reduce #'+ shares :key (lambda (s) (getf s :percent)))))
          (is (search "70%" html)))))))