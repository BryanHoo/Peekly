; 对每个性质断言其否定。全部返回 unsat 才表示这些模型没有反例。
(set-logic QF_NIA)

; OCR 识别框按中点从上到下、左边界从左到右。用整数表示六个有限坐标各自的大小次序，允许相等。
(declare-const ax Int)
(declare-const ay Int)
(declare-const bx Int)
(declare-const by Int)
(declare-const cx Int)
(declare-const cy Int)
(define-fun before ((x Int) (y Int) (u Int) (v Int)) Bool (ite (= y v) (< x u) (> y v)))
(push)
(assert (or (before ax ay ax ay)
            (and (before ax ay bx by) (before bx by cx cy) (not (before ax ay cx cy)))
            (and (not (before ax ay bx by)) (not (before bx by cx cy)) (before ax ay cx cy))))
(check-sat)
(pop)

; PixelSampler：任一合法行内的 [x0,x1) 不会读到行尾填充，也不要求最后一行有填充。
(declare-const w Int)
(declare-const h Int)
(declare-const stride Int)
(declare-const length Int)
(declare-const x0 Int)
(declare-const x1 Int)
(declare-const y Int)
(push)
(assert (and (<= 0 x0) (< x0 x1) (<= x1 w) (<= 0 y) (< y h)
             (>= stride (* 4 w)) (>= length (+ (* (- h 1) stride) (* 4 w)))))
(define-fun begin () Int (+ (* y stride) (* 4 x0)))
(define-fun end () Int (+ begin (* 4 (- x1 x0))))
(assert (or (< begin 0) (> end length) (> end (* (+ y 1) stride))))
(check-sat)
(pop)

; matchesPixels：在加位移之前检查上、下界，避免 y+dy 溢出。
(declare-const lo Int)
(declare-const hi Int)
(declare-const dy Int)
(push)
(assert (and (<= 0 lo) (<= lo y) (< y hi) (<= hi h)
             (>= dy (- lo)) (<= dy (- length hi))))
(assert (or (< (+ y dy) 0) (>= (+ y dy) length)))
(check-sat)
(pop)

; OCR 分栏：一个框不能同时属于左右两栏，也不能两栏都不属于。
; lo 和 hi 表示栏缝边界，统一放大到相同整数刻度。
(push)
(assert (and (< lo hi) (<= x0 x1) (distinct (<= x1 hi) (>= x0 lo))))
(assert (not (= 1 (+ (ite (<= x1 hi) 1 0) (ite (>= x0 lo) 1 0)))))
(check-sat)
(pop)

; OCRStripPlanner：相邻片段重叠或相接时，中点切分的左右半开区间恰好覆盖并集一次。
(push)
(assert (and (<= 0 x0) (<= x0 lo) (<= lo x1) (<= x1 hi) (<= x0 y) (< y hi)))
(define-fun cut () Int (+ lo (div (- x1 lo) 2)))
(assert (or (distinct cut (div (+ x1 lo) 2))
            (not (xor (and (<= x0 y) (< y cut) (< y x1)) (and (<= lo y) (<= cut y) (< y hi))))))
(check-sat)
(pop)

; detectActiveBands：计数达到阈值后跳过剩余行，与扫描到底的结果相同。
(push)
(assert (and (>= lo 4) (>= y lo) (>= hi 0)))
(assert (< (+ y hi) lo))
(check-sat)
(pop)

; InputReplacementSnapshot：非负坐标通过减法形式的范围检查后，可安全计算 NSMaxRange。
(push)
(assert (and (<= 0 x0) (<= 0 w) (<= x0 length) (<= w (- length x0)) (<= length 9223372036854775807)))
(assert (or (> (+ x0 w) length) (> (+ x0 w) 9223372036854775807)))
(check-sat)
(pop)

; 下一片的起点严格前进，落在上一片内或与之相接，终点不越界。lo 是本段起点，w 是段长，h 是重叠。
(push)
(assert (and (<= 0 lo) (<= 0 h) (< h w) (< (+ lo w) length)))
(define-fun next () Int (ite (< (- (+ lo w) h) (- length w)) (- (+ lo w) h) (- length w)))
(assert (or (<= next lo) (> next (+ lo w)) (> (+ next w) length)))
(check-sat)
(pop)

; 连续三个等长片段起点 x0、lo、hi 严格递增。即便尾段回拉导致三片相交，中间一段也不会被分配空区间。
(push)
(assert (and (<= 0 x0) (< x0 lo) (<= lo (+ x0 w)) (< lo hi) (<= hi (+ lo w))))
(define-fun lower () Int (+ lo (div (- (+ x0 w) lo) 2)))
(define-fun upper () Int (+ hi (div (- (+ lo w) hi) 2)))
(assert (or (< lower lo) (>= lower upper) (> upper (+ lo w))))
(check-sat)
(pop)

; transferStrips：非细长图的两个分支均满足分片循环的前置条件。中间加法不溢出，结果等于数学上向上取整的段长。
(push)
(assert (and (< 400 length) (<= length 9223372036854775807) (or (= h 2) (= h 4))))
(define-fun numerator () Int (+ (- length 400) h (- 1)))
(define-fun span () Int (+ 400 (ite (= h 2) (div numerator 2) (div numerator 4))))
(assert (or (> (+ (- length 400) h) 9223372036854775807) (<= span 400) (> span length)
            (< (* h (- span 400)) (- length 400)) (>= (* h (- span 401)) (- length 400))))
(check-sat)
(pop)

; SelectionBubbleInspection：任意可继续读取的前缀，曾读到空选区或旧文本后，即使末次超时也不能借菜单复制。
; 末次只可能由 empty 或 unavailable 分支进入菜单，protected 和 text 分支已直接返回。
(declare-const sawEmpty Bool)
(declare-const sawText Bool)
(declare-const emptyNow Bool)
(declare-const terminal Bool)
(declare-const menu Bool)
(push)
(define-fun newEmpty () Bool (or sawEmpty emptyNow))
(define-fun copyMenu () Bool (and (not sawText) (not terminal) (not newEmpty) menu))
(assert (and copyMenu (or sawText sawEmpty emptyNow terminal (not menu))))
(check-sat)
(pop)

; OCR 自动核对的单步归纳。计数器从零起步；若还未超限，只可能由本字符使任一阈值越界。
; x0、y 是前缀的非空行与非空白字符数，lo、hi 是阈值，0 表示停用。
(declare-const atLineStart Bool)
(declare-const blank Bool)
(push)
(define-fun exceeded ((a Int) (b Int)) Bool (or (and (> lo 0) (> a lo)) (and (> hi 0) (> b hi))))
(assert (and (>= x0 0) (>= y x0) (not (exceeded x0 y))))
(define-fun rows () Int (+ x0 (ite (and atLineStart (not blank)) 1 0)))
(define-fun chars () Int (+ y (ite blank 0 1)))
(assert (distinct (exceeded rows chars)
                  (and (not blank) (or (and atLineStart (> lo 0) (= x0 lo)) (and (> hi 0) (= y hi))))))
(check-sat)
(pop)
