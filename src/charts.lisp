(in-package :budget)

;;; =====================================================================
;;; charts.lisp — step 7: server-side SVG, zero JavaScript.
;;;
;;; The prototype wanted Highcharts (p.1, p.7). Decision 1 says no:
;;; charts are drawn here as inline <svg> markup — the home page gets
;;; a stock-style line of the last month's spending, the funds page
;;; gets per-budget spending-vs-target lines and a pie. The browser
;;; displays markup; there is no chart library, no CDN, no JSON
;;; endpoint, and no client JS.
;;;
;;; Why format and not cl-who for the tags: cl-who downcases every
;;; attribute name (this SBCL upcases keyword print names, and
;;; cl-who's maybe-downcase then lowercases the result), so SVG's one
;;; camelCase attribute — viewBox — cannot survive cl-who. The
;;; geometry is pure arithmetic below, the tags are assembled with
;;; format, and templates splice the result with cl-who's str, which
;;; writes raw (verified: str-splice preserves viewBox's case).
;;;
;;; Escaping discipline: only numbers and fixed words reach the <svg>
;;; (no user data in axis text or slice labels), so nothing inside
;;; the SVG needs escaping. Budget names live in the HTML legend,
;;; where cl-who escapes them.
;;;
;;; The big format strings below break lines with a trailing ~ at
;;; end of line: this SBCL's format swallows the ~-newline-plus-
;;; indent as a continuation, so the markup stays readable in source
;;; without a storm of newlines in the output. Verified in the chart
;;; tests; the SVG is whitespace-tolerant between elements anyway.
;;; =====================================================================

(defparameter +chart-accent+ "#2a6f6f"
  "The home line's color. Mirrors --accent in style.css; the SVG is
raw markup, so the hex rides along rather than a CSS variable.")

(defparameter +chart-palette+
  '("#4e79a7" "#f28e2b" "#e15759" "#76b7b2" "#59a14f" "#b07aa1" "#edc949" "#ff9da7")
  "Per-budget line and pie colors, cycled past eight budgets. The
legend swatches are painted from this same list — one source of
truth for color.")

(defparameter +chart-grid+ "#e3e3e0" "Gridlines.")
(defparameter +chart-ink+ "#6b6b66" "Axis text.")

(defparameter +home-window-days+ 30
  "The home chart's window: the last month, today included (p.1:
\"the past month's worth of spending\").")

(defparameter +funds-window-days+ 90
  "The funds charts' window: a quarter of history — enough to read a
trend without it turning into a picket fence.")

;;; ---------------------------------------------------------------------
;;; Windows and ledger data.
;;; ---------------------------------------------------------------------

(defun chart-window (&optional (days +home-window-days+))
  "VALUES FROM-ISO TO-ISO: the window's first and last day, TO-ISO
being today. Pure calendar math on top of iso-shift-days: the window
opens (1- DAYS) days before today and closes today."
  (let ((today (today-iso)))
    (values (iso-shift-days today (- (1- days))) today)))

(defun spending-by-day (budget-id from-iso to-iso)
  "Daily spend for one budget over [FROM-ISO, TO-ISO]: an alist of
(TX-DATE . SPENT-CENTS), oldest first, spend positive. Only expense
rows count — this is the spending chart, not a net-worth chart, and
a payday credit is not spending. The rows are re-consed into dotted
pairs: sqlite hands back 2-element lists, and cumulative-window
destructs this as (date . cents), which a list would poison."
  (with-db (d)
    (mapcar (lambda (row) (cons (first row) (second row)))
            (sqlite:execute-to-list
             d "SELECT tx_date, SUM(-amount_cents)
                  FROM transactions
                 WHERE budget_id = ? AND amount_cents < 0
                   AND tx_date >= ? AND tx_date <= ?
                 GROUP BY tx_date ORDER BY tx_date"
             budget-id from-iso to-iso))))

(defun cumulative-window (day-spent start-iso days)
  "The full-window cumulative spending series — the line the chart
draws. DAY-SPENT is spending-by-day's alist (only days with spend);
the answer has exactly DAYS points, oldest first, each a cell
(TX-DATE . CUMULATIVE-CENTS). Days with no spend carry the running
total forward: a stock chart is flat on the days nothing happened."
  (let ((table (make-hash-table :test #'equal)))
    (loop for (iso . cents) in day-spent
          do (incf (gethash iso table 0) cents))
    (let ((sum 0) (out nil))
      (loop for i below days
            for iso = (iso-shift-days start-iso i)
            do (incf sum (gethash iso table 0))
               (push (cons iso sum) out))
      (nreverse out))))

(defun truncate-at-deletion (series deleted-at)
  "Drop the points after DELETED-AT, inclusive: an ended budget's
line ends on the day it was deleted (p.7). NIL deleted-at keeps the
whole series. ISO dates sort lexicographically — the same promise
the schema makes SQLite keep — so this is a string comparison."
  (if (null deleted-at)
      series
      (loop for point in series
            while (or (string= (car point) deleted-at)
                      (string< (car point) deleted-at))
            collect point)))

(defun budget-chart-rows (user-id days)
  "One row per budget the user owns — INCLUDING soft-deleted ones
(p.7: history is sacred; an ended budget's line simply stops where
the ledger stops). Each row is a plist:

  :id :name :target-cents :deleted-at :series :spent-cents

:series is the truncated cumulative-window series (points after
deleted-at dropped — the budget ends on the day it was deleted),
:spent-cents the series' final cumulative total."
  (multiple-value-bind (from to) (chart-window days)
    (with-db (d)
      (mapcar (lambda (row)
                (destructuring-bind (id name target deleted) row
                  (let ((series (truncate-at-deletion
                                 (cumulative-window
                                  (spending-by-day id from to)
                                  from days)
                                 deleted)))
                    (list :id id :name name :target-cents target
                          :deleted-at deleted :series series
                          :spent-cents (if series
                                           (cdr (car (last series)))
                                           0)))))
              (sqlite:execute-to-list
               d "SELECT id, name, amount_cents, deleted_at
                    FROM budgets WHERE user_id = ? ORDER BY id"
               user-id)))))

;;; ---------------------------------------------------------------------
;;; Geometry: the "few dozen lines of arithmetic" the plan promised.
;;; ---------------------------------------------------------------------

(defun coord (x)
  "A coordinate as a whole-pixel integer string. Charts are ~640px
wide; sub-pixel precision is noise, and integers keep the points
strings short and the tests exact."
  (format nil "~D" (floor (+ (float x) 0.5))))

(defun scale-fraction (value max)
  "VALUE as a clamped 0..1 fraction of MAX. A nonpositive MAX maps
everything to zero: an empty chart is flat, never a division by
zero."
  (if (<= max 0)
      0.0
      (max 0.0 (min 1.0 (/ (float value) (float max))))))

(defun line-points (values x0 y0 plot-w plot-h max &key slots)
  "The SVG points string for VALUES (oldest first) over a plot area
of PLOT-W x PLOT-H with its top-left at (X0, Y0). Y is inverted —
MAX sits at the top, zero at the bottom — which is the only
surprising thing about it. SLOTS (default: the number of values) is
the full window length a truncated series still spaces against, so
an ended budget's line stops early instead of compressing."
  (let ((slots (or slots (length values)))
        (i 0)
        (parts nil))
    (dolist (v values)
      (let ((x (+ x0 (if (> slots 1)
                         (* i (/ plot-w (1- slots)))
                         (/ plot-w 2))))
            (y (+ y0 (* plot-h (- 1.0 (scale-fraction v max))))))
        (push (format nil "~A,~A" (coord x) (coord y)) parts))
      (incf i))
    (if (null parts)
        ""
        (format nil "~{~A~^ ~}" (nreverse parts)))))

(defun pie-point (cx cy r angle)
  "VALUES X Y: the point on the circle at ANGLE radians clockwise
from 12 o'clock. SVG's y axis grows downward, so x = cx + r sin and
y = cy - r cos; angle 0 is the top, pi/2 is 3 o'clock."
  (values (+ cx (* r (sin angle)))
          (- cy (* r (cos angle)))))

(defun pie-slice-path (cx cy r a0 a1)
  "The SVG path for the slice sweeping clockwise from A0 to A1
(radians, 0 = 12 o'clock, centered at CX/CY with radius R). A full
turn is two half arcs: a single arc command whose endpoints
coincide draws nothing, and a pie of one budget must draw a whole
circle."
  (multiple-value-bind (x0 y0) (pie-point cx cy r a0)
    (multiple-value-bind (x1 y1) (pie-point cx cy r a1)
      (if (>= (- a1 a0) (* 2 pi))
          (format nil "M ~A ~A A ~A ~A 0 1 1 ~A ~A A ~A ~A 0 1 1 ~A ~A Z"
                  (coord cx) (coord (- cy r))
                  (coord r) (coord r)
                  (coord cx) (coord (+ cy r))
                  (coord r) (coord r)
                  (coord cx) (coord (- cy r)))
          (format nil "M ~A ~A L ~A ~A A ~A ~A 0 ~D 1 ~A ~A Z"
                  (coord cx) (coord cy)
                  (coord x0) (coord y0)
                  (coord r) (coord r)
                  (if (> (- a1 a0) pi) 1 0)
                  (coord x1) (coord y1))))))

;;; ---------------------------------------------------------------------
;;; Shares: the pie's arithmetic.
;;; ---------------------------------------------------------------------

(defun percent-shares (total per-index-cents)
  "Integer percentages of TOTAL keyed by INDEX, summing to exactly
100 by largest remainder: every index gets the floor of its exact
share, and the leftover points go to the biggest fractional
remainders. PER-INDEX-CENTS is an alist of (INDEX . CENTS). TOTAL
<= 0 answers all zeros. Answers ((INDEX . PERCENT) ...)."
  (if (<= total 0)
      (mapcar (lambda (e) (cons (first e) 0)) per-index-cents)
      (let* ((floored (loop for (index . cents) in per-index-cents
                           for ex = (* 100.0 (/ (float cents) (float total)))
                           collect (list index cents (floor ex) (- ex (floor ex)))))
             (leftover (- 100 (reduce #'+ floored :key #'third))))
        ;; hand the leftover points to the biggest remainders
        (dolist (e (stable-sort (copy-list floored) #'> :key #'fourth))
          (when (plusp leftover)
            (incf (third e))
            (decf leftover)))
        (mapcar (lambda (e) (cons (first e) (third e))) floored))))

(defun budget-spend-shares (rows)
  "The pie's ingredients, from budget-chart-rows: one plist per
budget that spent anything in the window, in row order:

  :id :name :cents :percent :color-index

Percentages sum to exactly 100 (percent-shares). Color indexes
follow row order, so a budget's line color and pie slice color
always agree. Budgets with zero spend get no slice — a zero-width
wedge is noise — but the legend still lists them."
  (let* ((indexed (loop for row in rows
                        for i from 0
                        collect (cons i (max 0 (or (getf row :spent-cents) 0)))))
         (total (reduce #'+ indexed :key #'cdr))
         (pcts (percent-shares total indexed)))
    (loop for row in rows
          for i from 0
          for cents = (max 0 (or (getf row :spent-cents) 0))
          when (plusp cents)
          collect (list :id (getf row :id)
                        :name (getf row :name)
                        :cents cents
                        :percent (cdr (assoc i pcts))
                        :color-index (mod i (length +chart-palette+))))))

;;; ---------------------------------------------------------------------
;;; The home chart: a stock-style line of the last month's spend.
;;; ---------------------------------------------------------------------

(defparameter +home-chart-width+ 640)
(defparameter +home-chart-height+ 240)

(defun home-spending-svg (budget-id)
  "The home page's stock-style line: BUDGET-ID's cumulative spend
over the last month (today included), as inline SVG. The template
splices it raw; nothing in here is user data, so nothing here needs
escaping."
  (multiple-value-bind (from to) (chart-window +home-window-days+)
    (let* ((series (cumulative-window (spending-by-day budget-id from to)
                                      from +home-window-days+))
           (values (mapcar #'cdr series))
           (max (reduce #'max values))
           (x0 64) (y0 16) (pw 560) (ph 192)
           (bottom (+ y0 ph))
           (points (line-points values x0 y0 pw ph max))
           (last-x (+ x0 pw))
           (last-y (+ y0 (* ph (- 1.0 (scale-fraction (cdr (car (last series))) max)))))
           (grid (sort (delete-duplicates (list 0 (floor max 2) max)) #'<))
           (grid-str (with-output-to-string (s)
                       (dolist (v grid)
                         (let ((y (+ y0 (* ph (- 1.0 (scale-fraction v max))))))
                           (format s "<line x1='~A' y1='~A' x2='~A' y2='~A' stroke='~A'/>~
                                 <text x='~A' y='~A' fill='~A' font-size='11' text-anchor='end'>~A</text>"
                                   x0 (coord y) last-x (coord y) +chart-grid+
                                   (- x0 8) (+ y 4) +chart-ink+
                                   (format-dollars v)))))))
      (format nil
              "<svg viewBox='0 0 ~D ~D' width='~D' height='~D' role='img' aria-label='spending over the last ~D days'>~
               ~A~
               <polygon points='~A ~A,~A ~A,~A' fill='~A' opacity='0.12'/>~
               <polyline points='~A' fill='none' stroke='~A' stroke-width='2'/>~
               <circle cx='~A' cy='~A' r='3' fill='~A'/>~
               <text x='~A' y='~A' fill='~A' font-size='11' text-anchor='start'>~A</text>~
               <text x='~A' y='~A' fill='~A' font-size='11' text-anchor='end'>~A</text>~
               </svg>"
              +home-chart-width+ +home-chart-height+
              +home-chart-width+ +home-chart-height+
              +home-window-days+
              grid-str
              points last-x (coord bottom) x0 (coord bottom)
              +chart-accent+
              points +chart-accent+
              last-x (coord last-y) +chart-accent+
              x0 (+ bottom 18) +chart-ink+ (subseq from 5)
              last-x (+ bottom 18) +chart-ink+ (subseq to 5)))))

(defun window-spend-total (budget-id)
  "The window's total spend, cents — the caption's number. Recomputed
rather than threaded out of home-spending-svg: a second indexed SUM
is cheaper than the plumbing, and this is a page load, not a hot
loop."
  (multiple-value-bind (from to) (chart-window +home-window-days+)
    (let ((series (cumulative-window (spending-by-day budget-id from to)
                                     from +home-window-days+)))
      (if series (cdr (car (last series))) 0))))

(defun render-home-chart (budget-id)
  "The home chart slot's content: the last-month spending line as
inline SVG plus a caption naming the window and its total. An HTML
fragment — the template splices it with cl-who's str."
  (with-html-output-to-string (s)
    (htm
     (str (home-spending-svg budget-id))
     (:p :class "chart-caption"
         (str (format nil "spending over the last ~D days — ~A total"
                      +home-window-days+
                      (format-dollars (window-spend-total budget-id))))))))

;;; ---------------------------------------------------------------------
;;; The funds charts: spending-vs-target lines and the spend pie.
;;; ---------------------------------------------------------------------

(defparameter +funds-chart-width+ 640)
(defparameter +funds-chart-height+ 260)

(defun funds-lines-svg (rows)
  "One cumulative-spending line per budget over the funds window,
each with its target as a dashed line in the same color — the funds
page's \"spending vs budget amount at a point in time\" (the
prototype's words). Shared y axis: the honest scale even when one
envelope dwarfs the rest."
  (let* ((x0 64) (y0 16) (pw 560) (ph 212)
         (slots +funds-window-days+)
         (series-max (reduce #'max
                             (mapcan (lambda (r) (mapcar #'cdr (getf r :series))) rows)
                             :initial-value 1))
         (target-max (reduce #'max rows
                             :key (lambda (r) (or (getf r :target-cents) 0))
                             :initial-value 1))
         (max (max series-max target-max))
         (grid (sort (delete-duplicates (list 0 (floor max 2) max)) #'<))
         (bottom (+ y0 ph))
         (body (with-output-to-string (s)
                 (dolist (v grid)
                   (let ((y (+ y0 (* ph (- 1.0 (scale-fraction v max))))))
                     (format s "<line x1='~A' y1='~A' x2='~A' y2='~A' stroke='~A'/>~
                           <text x='~A' y='~A' fill='~A' font-size='11' text-anchor='end'>~A</text>"
                             x0 (coord y) (+ x0 pw) (coord y) +chart-grid+
                             (- x0 8) (+ y 4) +chart-ink+
                             (format-dollars v))))
                 (loop for row in rows
                       for i from 0
                       for color = (nth (mod i (length +chart-palette+)) +chart-palette+)
                       do (let* ((series (getf row :series))
                                 (target (or (getf row :target-cents) 0))
                                 (ty (+ y0 (* ph (- 1.0 (scale-fraction target max)))))
                                 (points (line-points (mapcar #'cdr series)
                                                      x0 y0 pw ph max
                                                      :slots slots)))
                            (format s "<line x1='~A' y1='~A' x2='~A' y2='~A' stroke='~A' stroke-width='2' stroke-dasharray='6 5' opacity='0.75'/>"
                                    x0 (coord ty) (+ x0 pw) (coord ty) color)
                            (when (> (length series) 0)
                              (format s "<polyline points='~A' fill='none' stroke='~A' stroke-width='2'/>"
                                      points color)))))))
    (multiple-value-bind (from to) (chart-window +funds-window-days+)
      (format nil
              "<svg viewBox='0 0 ~D ~D' width='~D' height='~D' role='img' aria-label='spending versus target per budget'>~
               ~A~
               <text x='~A' y='~A' fill='~A' font-size='11' text-anchor='start'>~A</text>~
               <text x='~A' y='~A' fill='~A' font-size='11' text-anchor='end'>~A</text>~
               </svg>"
              +funds-chart-width+ +funds-chart-height+
              +funds-chart-width+ +funds-chart-height+
              body
              x0 (+ bottom 18) +chart-ink+ (subseq from 5)
              (+ x0 pw) (+ bottom 18) +chart-ink+ (subseq to 5)))))

(defun funds-pie-svg (shares)
  "The funds pie: each slice's angle is its share of the window's
total spend (\"make sure we get piecharts!\", the prototype's
words). Percent labels ride inside slices wide enough to hold them;
names live in the HTML legend. One budget at 100% draws a full
circle — two half arcs, because a single arc cannot."
  (let ((cx 130) (cy 130) (r 104)
        (total (reduce #'+ shares :key (lambda (sh) (or (getf sh :cents) 0))))
        (angle 0.0)
        (parts nil))
    (dolist (sh shares)
      (let* ((cents (or (getf sh :cents) 0))
             (frac (if (<= total 0) 0.0 (/ (float cents) (float total))))
             (a0 angle)
             (a1 (+ angle (* 2 pi frac)))
             (color (nth (mod (or (getf sh :color-index) 0) (length +chart-palette+))
                         +chart-palette+)))
        (push (format nil "<path d='~A' fill='~A'/>"
                      (pie-slice-path cx cy r a0 a1) color)
              parts)
        (when (>= frac 0.05)
          (multiple-value-bind (tx ty)
              (pie-point cx cy (* r 0.62) (/ (+ a0 a1) 2))
            (push (format nil "<text x='~A' y='~A' fill='#ffffff' font-size='12' text-anchor='middle' dominant-baseline='central'>~D%</text>"
                          (coord tx) (coord ty) (or (getf sh :percent) 0))
                  parts)))
        (setf angle a1)))
    (format nil
            "<svg viewBox='0 0 260 260' width='260' height='260' role='img' aria-label='share of spending by budget'>~{~A~^ ~}</svg>"
            (nreverse parts))))

(defun render-funds-charts (user-id)
  "The funds chart section: per-budget spending-vs-target lines and
the spend-share pie over the funds window, with an HTML legend. An
HTML fragment — budget names are escaped by cl-who here, the SVG
splices raw. The template calls this with str."
  (let* ((rows (budget-chart-rows user-id +funds-window-days+))
         (shares (budget-spend-shares rows))
         (pct-by-id (loop for sh in shares
                          collect (cons (getf sh :id) (getf sh :percent)))))
    (with-html-output-to-string (s)
      (htm
       (str (funds-lines-svg rows))
       (:p :class "chart-caption"
           (str (format nil "cumulative spend vs target — last ~D days; dashed lines are targets"
                        +funds-window-days+)))
       (if (null shares)
           (htm
            (:p :class "chart-caption"
                (str "no spending in the window — the pie is empty by construction")))
           (htm
            (str (funds-pie-svg shares))
            (:p :class "chart-caption"
                (str "share of the window's spend"))))
       (:ul :class "chart-legend"
            (loop for row in rows
                  for i from 0
                  for color = (nth (mod i (length +chart-palette+)) +chart-palette+)
                  do (htm
                      (:li
                       (:span :class "chart-swatch"
                              :style (format nil "background:~A" color))
                       (:strong (esc (getf row :name)))
                       (str (format nil " — target ~A — spent ~A"
                                    (format-dollars (or (getf row :target-cents) 0))
                                    (format-dollars (or (getf row :spent-cents) 0))))
                       (let ((pct (cdr (assoc (getf row :id) pct-by-id))))
                         (when pct
                           (str (format nil " — ~D% of spend" pct))))
                       (when (getf row :deleted-at)
                         (str (format nil " — ended ~A" (getf row :deleted-at))))))))))))