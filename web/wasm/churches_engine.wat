;; ============================================================================
;; Roșiori Map – Churches & Pilgrimage WebAssembly Engine (WASM 1.0 MVP)
;; ----------------------------------------------------------------------------
;; Pure standalone WebAssembly module (zero JS imports) targeting WASM 1.0 MVP
;; for full compatibility across desktop browsers and Android WebView (API 24+).
;;
;; Memory Layout (2 pages = 131,072 bytes):
;;   0x0100 : total_churches (i32)
;;   0x0104 : result_count   (i32)
;;   0x0108 : route_count    (i32)
;;   0x0110 : route_total_km (f64)
;;   0x0118 : route_total_min(i32)
;;   0x0120 : heap_top       (i32, starts at 0x4000)
;;   0x0124 : query_len      (i32)
;;   0x0400 : query_buf      (1024 bytes UTF-8 / folded ASCII)
;;   0x0800 : staging_buf    (2048 bytes UTF-8 church searchable text)
;;   0x1000 : church_records (64 slots * 64 bytes = 4096 bytes)
;;   0x2000 : filter_results (64 slots * 32 bytes = 2048 bytes)
;;   0x3000 : route_work     (selected church indices, max 64 * 4 bytes)
;;   0x3100 : route_visited  (64 * 4 bytes)
;;   0x3400 : route_stops    (64 slots * 24 bytes = 1536 bytes)
;;   0x4000+: folded ASCII text heap
;; ============================================================================
(module
  (memory (export "memory") 2)

  ;; ABI & Engine Constants
  (func (export "wasm_version") (result i32)
    (i32.const 101))

  (func (export "get_engine_abi") (result i32)
    (i32.const 0x0100))

  (func (export "get_query_buf_ptr") (result i32)
    (i32.const 0x0400))

  (func (export "get_staging_buf_ptr") (result i32)
    (i32.const 0x0800))

  (func (export "get_results_ptr") (result i32)
    (i32.const 0x2000))

  (func (export "get_route_stops_ptr") (result i32)
    (i32.const 0x3400))

  (func (export "get_route_total_km") (result f64)
    (f64.load (i32.const 0x0110)))

  (func (export "get_route_total_min") (result i32)
    (i32.load (i32.const 0x0118)))

  (func (export "get_church_count") (result i32)
    (i32.load (i32.const 0x0100)))

  ;; --------------------------------------------------------------------------
  ;; Reset registry & text heap
  ;; --------------------------------------------------------------------------
  (func (export "reset_registry")
    (i32.store (i32.const 0x0100) (i32.const 0))
    (i32.store (i32.const 0x0104) (i32.const 0))
    (i32.store (i32.const 0x0108) (i32.const 0))
    (f64.store (i32.const 0x0110) (f64.const 0.0))
    (i32.store (i32.const 0x0118) (i32.const 0))
    (i32.store (i32.const 0x0120) (i32.const 0x4000))
    (i32.store (i32.const 0x0124) (i32.const 0)))

  ;; --------------------------------------------------------------------------
  ;; UTF-8 Romanian diacritic + uppercase folding into lowercase ASCII
  ;; Reads `src_len` bytes from `src_ptr`, writes folded bytes to `dst_ptr`,
  ;; returns folded length.
  ;; --------------------------------------------------------------------------
  (func $fold_utf8 (param $src_ptr i32) (param $src_len i32) (param $dst_ptr i32) (result i32)
    (local $i i32)
    (local $out i32)
    (local $b0 i32)
    (local $b1 i32)
    (local.set $i (i32.const 0))
    (local.set $out (i32.const 0))
    (block $break
      (loop $lp
        (br_if $break (i32.ge_u (local.get $i) (local.get $src_len)))
        (local.set $b0 (i32.load8_u (i32.add (local.get $src_ptr) (local.get $i))))
        ;; ASCII fast-path
        (if (i32.lt_u (local.get $b0) (i32.const 0x80))
          (then
            ;; A-Z -> a-z
            (if (i32.and (i32.ge_u (local.get $b0) (i32.const 65)) (i32.le_u (local.get $b0) (i32.const 90)))
              (then (local.set $b0 (i32.add (local.get $b0) (i32.const 32)))))
            (i32.store8 (i32.add (local.get $dst_ptr) (local.get $out)) (local.get $b0))
            (local.set $out (i32.add (local.get $out) (i32.const 1)))
            (local.set $i (i32.add (local.get $i) (i32.const 1))))
          (else
            ;; 2-byte UTF-8 Romanian diacritics
            (if (i32.and
                  (i32.lt_u (i32.add (local.get $i) (i32.const 1)) (local.get $src_len))
                  (i32.eq (i32.and (local.get $b0) (i32.const 0xE0)) (i32.const 0xC0)))
              (then
                (local.set $b1 (i32.load8_u (i32.add (local.get $src_ptr) (i32.add (local.get $i) (i32.const 1)))))
                ;; Default fallback space for unknown 2-byte symbol unless matched
                (if (i32.or
                      (i32.and (i32.eq (local.get $b0) (i32.const 0xC4)) (i32.or (i32.eq (local.get $b1) (i32.const 0x82)) (i32.eq (local.get $b1) (i32.const 0x83))))
                      (i32.and (i32.eq (local.get $b0) (i32.const 0xC3)) (i32.or (i32.eq (local.get $b1) (i32.const 0x82)) (i32.eq (local.get $b1) (i32.const 0xA2)))))
                  (then
                    (i32.store8 (i32.add (local.get $dst_ptr) (local.get $out)) (i32.const 97)) ;; 'a'
                    (local.set $out (i32.add (local.get $out) (i32.const 1))))
                  (else
                    (if (i32.and (i32.eq (local.get $b0) (i32.const 0xC3)) (i32.or (i32.eq (local.get $b1) (i32.const 0x8E)) (i32.eq (local.get $b1) (i32.const 0xAE))))
                      (then
                        (i32.store8 (i32.add (local.get $dst_ptr) (local.get $out)) (i32.const 105)) ;; 'i'
                        (local.set $out (i32.add (local.get $out) (i32.const 1))))
                      (else
                        (if (i32.or
                              (i32.and (i32.eq (local.get $b0) (i32.const 0xC8)) (i32.or (i32.eq (local.get $b1) (i32.const 0x98)) (i32.eq (local.get $b1) (i32.const 0x99))))
                              (i32.and (i32.eq (local.get $b0) (i32.const 0xC5)) (i32.or (i32.eq (local.get $b1) (i32.const 0x9E)) (i32.eq (local.get $b1) (i32.const 0x9F)))))
                          (then
                            (i32.store8 (i32.add (local.get $dst_ptr) (local.get $out)) (i32.const 115)) ;; 's'
                            (local.set $out (i32.add (local.get $out) (i32.const 1))))
                          (else
                            (if (i32.or
                                  (i32.and (i32.eq (local.get $b0) (i32.const 0xC8)) (i32.or (i32.eq (local.get $b1) (i32.const 0x9A)) (i32.eq (local.get $b1) (i32.const 0x9B))))
                                  (i32.and (i32.eq (local.get $b0) (i32.const 0xC5)) (i32.or (i32.eq (local.get $b1) (i32.const 0xA2)) (i32.eq (local.get $b1) (i32.const 0xA3)))))
                              (then
                                (i32.store8 (i32.add (local.get $dst_ptr) (local.get $out)) (i32.const 116)) ;; 't'
                                (local.set $out (i32.add (local.get $out) (i32.const 1)))))))))))
                (local.set $i (i32.add (local.get $i) (i32.const 2))))
              (else
                ;; Skip 3-byte / 4-byte UTF-8 punctuation cleanly (e.g. „ ” — •)
                (local.set $i (i32.add (local.get $i) (i32.const 1)))))))
        (br $lp)))
    (local.get $out))

  ;; Fold query bytes placed in 0x0400 and store folded length at 0x0124
  (func (export "commit_query") (param $raw_len i32) (result i32)
    (local $clamped i32)
    (local $folded i32)
    (local.set $clamped
      (if (result i32) (i32.gt_s (local.get $raw_len) (i32.const 512))
        (then (i32.const 512))
        (else (if (result i32) (i32.lt_s (local.get $raw_len) (i32.const 0)) (then (i32.const 0)) (else (local.get $raw_len))))))
    (local.set $folded (call $fold_utf8 (i32.const 0x0400) (local.get $clamped) (i32.const 0x0400)))
    (i32.store (i32.const 0x0124) (local.get $folded))
    (local.get $folded))

  ;; Register one church; searchable UTF-8 text is staged in 0x0800 (length = text_raw_len).
  ;; Returns assigned slot index, or -1 if full/overflow.
  (func (export "register_church")
    (param $id_idx i32)
    (param $lat f64)
    (param $lng f64)
    (param $founded_year i32)
    (param $cat_flags i32)
    (param $hram_month i32)
    (param $hram_day i32)
    (param $movable_type i32)
    (param $open_min i32)
    (param $close_min i32)
    (param $liturgy_start i32)
    (param $liturgy_end i32)
    (param $text_raw_len i32)
    (result i32)
    (local $count i32)
    (local $rec i32)
    (local $heap i32)
    (local $clamped i32)
    (local $folded_len i32)
    (local $need_bytes i32)
    (local $cur_bytes i32)
    (local $add_pages i32)
    (local.set $count (i32.load (i32.const 0x0100)))
    (if (i32.ge_s (local.get $count) (i32.const 64))
      (then (return (i32.const -1))))
    (local.set $clamped
      (if (result i32) (i32.gt_s (local.get $text_raw_len) (i32.const 2048))
        (then (i32.const 2048))
        (else (if (result i32) (i32.lt_s (local.get $text_raw_len) (i32.const 0)) (then (i32.const 0)) (else (local.get $text_raw_len))))))
    (local.set $heap (i32.load (i32.const 0x0120)))
    (local.set $need_bytes (i32.add (local.get $heap) (local.get $clamped)))
    (local.set $cur_bytes (i32.mul (memory.size) (i32.const 65536)))
    (if (i32.gt_u (local.get $need_bytes) (local.get $cur_bytes))
      (then
        (local.set $add_pages (i32.add (i32.div_u (i32.sub (local.get $need_bytes) (local.get $cur_bytes)) (i32.const 65536)) (i32.const 1)))
        (if (i32.lt_s (memory.grow (local.get $add_pages)) (i32.const 0))
          (then (return (i32.const -1))))))
    (local.set $folded_len (call $fold_utf8 (i32.const 0x0800) (local.get $clamped) (local.get $heap)))
    (i32.store (i32.const 0x0120) (i32.add (local.get $heap) (local.get $folded_len)))

    (local.set $rec (i32.add (i32.const 0x1000) (i32.mul (local.get $count) (i32.const 64))))
    (f64.store offset=0 (local.get $rec) (local.get $lat))
    (f64.store offset=8 (local.get $rec) (local.get $lng))
    (i32.store offset=16 (local.get $rec) (local.get $id_idx))
    (i32.store offset=20 (local.get $rec) (local.get $founded_year))
    (i32.store offset=24 (local.get $rec) (local.get $cat_flags))
    (i32.store offset=28 (local.get $rec) (local.get $hram_month))
    (i32.store offset=32 (local.get $rec) (local.get $hram_day))
    (i32.store offset=36 (local.get $rec) (local.get $movable_type))
    (i32.store offset=40 (local.get $rec) (local.get $open_min))
    (i32.store offset=44 (local.get $rec) (local.get $close_min))
    (i32.store offset=48 (local.get $rec) (local.get $liturgy_start))
    (i32.store offset=52 (local.get $rec) (local.get $liturgy_end))
    (i32.store offset=56 (local.get $rec) (local.get $heap))
    (i32.store offset=60 (local.get $rec) (local.get $folded_len))

    (i32.store (i32.const 0x0100) (i32.add (local.get $count) (i32.const 1)))
    (local.get $count))

  ;; --------------------------------------------------------------------------
  ;; Pure WebAssembly Trigonometric Functions & Haversine Distance (f64)
  ;; --------------------------------------------------------------------------
  (func $sin (param $x f64) (result f64)
    (local $pi f64)
    (local $twopi f64)
    (local $halfpi f64)
    (local $k f64)
    (local $x2 f64)
    (local.set $pi (f64.const 3.141592653589793))
    (local.set $twopi (f64.const 6.283185307179586))
    (local.set $halfpi (f64.const 1.5707963267948966))
    ;; Reduce x to [-pi, pi]
    (local.set $k (f64.nearest (f64.div (local.get $x) (local.get $twopi))))
    (local.set $x (f64.sub (local.get $x) (f64.mul (local.get $k) (local.get $twopi))))
    ;; Fold to [-pi/2, pi/2]
    (if (f64.gt (local.get $x) (local.get $halfpi))
      (then (local.set $x (f64.sub (local.get $pi) (local.get $x)))))
    (if (f64.lt (local.get $x) (f64.neg (local.get $halfpi)))
      (then (local.set $x (f64.sub (f64.neg (local.get $pi)) (local.get $x)))))
    (local.set $x2 (f64.mul (local.get $x) (local.get $x)))
    ;; Horner's form of 7-term Taylor polynomial for sin(x)
    (f64.mul (local.get $x)
      (f64.add (f64.const 1.0)
        (f64.mul (local.get $x2)
          (f64.add (f64.const -0.16666666666666666)
            (f64.mul (local.get $x2)
              (f64.add (f64.const 0.008333333333333333)
                (f64.mul (local.get $x2)
                  (f64.add (f64.const -0.0001984126984126984)
                    (f64.mul (local.get $x2)
                      (f64.add (f64.const 2.7557319223985893e-6)
                        (f64.mul (local.get $x2)
                          (f64.add (f64.const -2.505210838544172e-8)
                            (f64.mul (local.get $x2) (f64.const 1.6059043836821613e-10)))))))))))))))

  (func $cos (param $x f64) (result f64)
    (call $sin (f64.add (local.get $x) (f64.const 1.5707963267948966))))

  (func $atan_unit (param $z f64) (result f64)
    ;; Assumes 0 <= z <= 1; uses argument reduction at tan(pi/12)
    (local $t f64)
    (local $t2 f64)
    (local $offset f64)
    (local $sqrt3 f64)
    (local.set $sqrt3 (f64.const 1.7320508075688772))
    (if (f64.gt (local.get $z) (f64.const 0.2679491924311227))
      (then
        (local.set $t
          (f64.div
            (f64.sub (f64.mul (local.get $z) (local.get $sqrt3)) (f64.const 1.0))
            (f64.add (local.get $z) (local.get $sqrt3))))
        (local.set $offset (f64.const 0.5235987755982989))) ;; pi / 6
      (else
        (local.set $t (local.get $z))
        (local.set $offset (f64.const 0.0))))
    (local.set $t2 (f64.mul (local.get $t) (local.get $t)))
    (f64.add (local.get $offset)
      (f64.mul (local.get $t)
        (f64.add (f64.const 1.0)
          (f64.mul (local.get $t2)
            (f64.add (f64.const -0.3333333333333333)
              (f64.mul (local.get $t2)
                (f64.add (f64.const 0.2)
                  (f64.mul (local.get $t2)
                    (f64.add (f64.const -0.14285714285714285)
                      (f64.mul (local.get $t2)
                        (f64.add (f64.const 0.1111111111111111)
                          (f64.mul (local.get $t2)
                            (f64.add (f64.const -0.09090909090909091)
                              (f64.mul (local.get $t2) (f64.const 0.07692307692307693))))))))))))))))

  (func $atan (param $z f64) (result f64)
    (local $neg i32)
    (local $az f64)
    (local $res f64)
    (local.set $neg (f64.lt (local.get $z) (f64.const 0.0)))
    (local.set $az (f64.abs (local.get $z)))
    (if (f64.gt (local.get $az) (f64.const 1.0))
      (then (local.set $res (f64.sub (f64.const 1.5707963267948966) (call $atan_unit (f64.div (f64.const 1.0) (local.get $az))))))
      (else (local.set $res (call $atan_unit (local.get $az)))))
    (if (result f64) (local.get $neg)
      (then (f64.neg (local.get $res)))
      (else (local.get $res))))

  (func $atan2 (param $y f64) (param $x f64) (result f64)
    (local $pi f64)
    (local $halfpi f64)
    (local.set $pi (f64.const 3.141592653589793))
    (local.set $halfpi (f64.const 1.5707963267948966))
    (if (f64.gt (local.get $x) (f64.const 0.0))
      (then (return (call $atan (f64.div (local.get $y) (local.get $x))))))
    (if (f64.lt (local.get $x) (f64.const 0.0))
      (then
        (if (f64.ge (local.get $y) (f64.const 0.0))
          (then (return (f64.add (call $atan (f64.div (local.get $y) (local.get $x))) (local.get $pi))))
          (else (return (f64.sub (call $atan (f64.div (local.get $y) (local.get $x))) (local.get $pi)))))))
    (if (f64.gt (local.get $y) (f64.const 0.0))
      (then (return (local.get $halfpi))))
    (if (f64.lt (local.get $y) (f64.const 0.0))
      (then (return (f64.neg (local.get $halfpi)))))
    (f64.const 0.0))

  (func $haversine_km (export "haversine_km") (param $lat1 f64) (param $lng1 f64) (param $lat2 f64) (param $lng2 f64) (result f64)
    (local $r f64)
    (local $dlat f64)
    (local $dlng f64)
    (local $slat f64)
    (local $slng f64)
    (local $a f64)
    (local.set $r (f64.const 0.017453292519943295)) ;; pi / 180
    (local.set $dlat (f64.mul (f64.sub (local.get $lat2) (local.get $lat1)) (local.get $r)))
    (local.set $dlng (f64.mul (f64.sub (local.get $lng2) (local.get $lng1)) (local.get $r)))
    (local.set $slat (call $sin (f64.mul (local.get $dlat) (f64.const 0.5))))
    (local.set $slng (call $sin (f64.mul (local.get $dlng) (f64.const 0.5))))
    (local.set $a
      (f64.add
        (f64.mul (local.get $slat) (local.get $slat))
        (f64.mul
          (f64.mul
            (call $cos (f64.mul (local.get $lat1) (local.get $r)))
            (call $cos (f64.mul (local.get $lat2) (local.get $r))))
          (f64.mul (local.get $slng) (local.get $slng)))))
    (local.set $a (f64.min (f64.const 1.0) (f64.max (f64.const 0.0) (local.get $a))))
    (f64.mul
      (f64.const 12742.0) ;; 2 * 6371 km
      (call $atan2 (f64.sqrt (local.get $a)) (f64.sqrt (f64.sub (f64.const 1.0) (local.get $a))))))

  ;; --------------------------------------------------------------------------
  ;; Calendar & Orthodox Pascha Computations (Gregorian JDN & Meeus Pascha)
  ;; --------------------------------------------------------------------------
  (func $ymd_to_jdn (param $y i32) (param $m i32) (param $d i32) (result i32)
    (local $a i32)
    (local $ym i32)
    (local $mm i32)
    (local.set $a (i32.div_s (i32.sub (i32.const 14) (local.get $m)) (i32.const 12)))
    (local.set $ym (i32.sub (i32.add (local.get $y) (i32.const 4800)) (local.get $a)))
    (local.set $mm (i32.sub (i32.add (local.get $m) (i32.mul (i32.const 12) (local.get $a))) (i32.const 3)))
    (i32.sub
      (i32.add
        (i32.add
          (local.get $d)
          (i32.div_s (i32.add (i32.mul (i32.const 153) (local.get $mm)) (i32.const 2)) (i32.const 5)))
        (i32.add
          (i32.mul (i32.const 365) (local.get $ym))
          (i32.sub
            (i32.add (i32.div_s (local.get $ym) (i32.const 4)) (i32.div_s (local.get $ym) (i32.const 400)))
            (i32.div_s (local.get $ym) (i32.const 100)))))
      (i32.const 32045)))

  ;; Converts JDN to packed YYYYMMDD integer
  (func $jdn_to_ymd (param $jdn i32) (result i32)
    (local $a i32)
    (local $b i32)
    (local $c i32)
    (local $d i32)
    (local $e i32)
    (local $m i32)
    (local $day i32)
    (local $month i32)
    (local $year i32)
    (local.set $a (i32.add (local.get $jdn) (i32.const 32044)))
    (local.set $b (i32.div_s (i32.add (i32.mul (i32.const 4) (local.get $a)) (i32.const 3)) (i32.const 146097)))
    (local.set $c (i32.sub (local.get $a) (i32.div_s (i32.mul (i32.const 146097) (local.get $b)) (i32.const 4))))
    (local.set $d (i32.div_s (i32.add (i32.mul (i32.const 4) (local.get $c)) (i32.const 3)) (i32.const 1461)))
    (local.set $e (i32.sub (local.get $c) (i32.div_s (i32.mul (i32.const 1461) (local.get $d)) (i32.const 4))))
    (local.set $m (i32.div_s (i32.add (i32.mul (i32.const 5) (local.get $e)) (i32.const 2)) (i32.const 153)))
    (local.set $day (i32.add (i32.sub (local.get $e) (i32.div_s (i32.add (i32.mul (i32.const 153) (local.get $m)) (i32.const 2)) (i32.const 5))) (i32.const 1)))
    (local.set $month (i32.sub (i32.add (local.get $m) (i32.const 3)) (i32.mul (i32.const 12) (i32.div_s (local.get $m) (i32.const 10)))))
    (local.set $year (i32.add (i32.sub (i32.add (i32.mul (i32.const 100) (local.get $b)) (local.get $d)) (i32.const 4800)) (i32.div_s (local.get $m) (i32.const 10))))
    (i32.add (i32.mul (local.get $year) (i32.const 10000)) (i32.add (i32.mul (local.get $month) (i32.const 100)) (local.get $day))))

  ;; Returns Gregorian JDN of Orthodox Pascha (Easter Sunday) for `year`
  (func $orthodox_easter_jdn (param $y i32) (result i32)
    (local $a i32)
    (local $b i32)
    (local $c i32)
    (local $d i32)
    (local $e i32)
    (local $j_m i32)
    (local $j_d i32)
    (local $jul_jdn i32)
    (local $shift i32)
    (local.set $a (i32.rem_s (local.get $y) (i32.const 4)))
    (local.set $b (i32.rem_s (local.get $y) (i32.const 7)))
    (local.set $c (i32.rem_s (local.get $y) (i32.const 19)))
    (local.set $d (i32.rem_s (i32.add (i32.mul (i32.const 19) (local.get $c)) (i32.const 15)) (i32.const 30)))
    (local.set $e (i32.rem_s (i32.add (i32.sub (i32.add (i32.mul (i32.const 2) (local.get $a)) (i32.mul (i32.const 4) (local.get $b))) (local.get $d)) (i32.const 34)) (i32.const 7)))
    (local.set $j_m (i32.div_s (i32.add (i32.add (local.get $d) (local.get $e)) (i32.const 114)) (i32.const 31)))
    (local.set $j_d (i32.add (i32.rem_s (i32.add (i32.add (local.get $d) (local.get $e)) (i32.const 114)) (i32.const 31)) (i32.const 1)))
    ;; Julian calendar JDN formula (j_m is always 3 or 4, so a = 0 => ym = y+4800, mm = j_m-3)
    (local.set $jul_jdn
      (i32.sub
        (i32.add
          (i32.add (local.get $j_d) (i32.div_s (i32.add (i32.mul (i32.const 153) (i32.sub (local.get $j_m) (i32.const 3))) (i32.const 2)) (i32.const 5)))
          (i32.add (i32.mul (i32.const 365) (i32.add (local.get $y) (i32.const 4800))) (i32.div_s (i32.add (local.get $y) (i32.const 4800)) (i32.const 4))))
        (i32.const 32083)))
    ;; Note: Julian JDN already represents the exact physical day on the Gregorian calendar!
    (local.get $jul_jdn))

  (func (export "compute_orthodox_easter_ymd") (param $y i32) (result i32)
    (call $jdn_to_ymd (call $orthodox_easter_jdn (local.get $y))))

  ;; Compute JDN of a church's feast day (hram) in a given year
  (func $church_hram_jdn (param $rec i32) (param $year i32) (result i32)
    (local $mtype i32)
    (local $hm i32)
    (local $hd i32)
    (local.set $mtype (i32.load offset=36 (local.get $rec)))
    (if (i32.eq (local.get $mtype) (i32.const 1))
      ;; Sâmbăta Sfântului Teodor = Pascha - 43 days (1st Saturday of Great Lent)
      (then (return (i32.sub (call $orthodox_easter_jdn (local.get $year)) (i32.const 43)))))
    (if (i32.eq (local.get $mtype) (i32.const 2))
      ;; Sfânta Treime = Pascha + 50 days (Monday after Pentecost)
      (then (return (i32.add (call $orthodox_easter_jdn (local.get $year)) (i32.const 50)))))
    (local.set $hm (i32.load offset=28 (local.get $rec)))
    (local.set $hd (i32.load offset=32 (local.get $rec)))
    (if (i32.or (i32.le_s (local.get $hm) (i32.const 0)) (i32.le_s (local.get $hd) (i32.const 0)))
      (then (return (i32.const 0))))
    (call $ymd_to_jdn (local.get $year) (local.get $hm) (local.get $hd)))

  ;; Computes next Hram JDN >= cur_jdn (for cur_year or cur_year+1)
  (func $next_hram_jdn (param $rec i32) (param $cur_year i32) (param $cur_jdn i32) (result i32)
    (local $j1 i32)
    (local.set $j1 (call $church_hram_jdn (local.get $rec) (local.get $cur_year)))
    (if (i32.le_s (local.get $j1) (i32.const 0))
      (then (return (i32.const -1))))
    (if (i32.ge_s (local.get $j1) (local.get $cur_jdn))
      (then (return (local.get $j1))))
    (call $church_hram_jdn (local.get $rec) (i32.add (local.get $cur_year) (i32.const 1))))

  ;; Exported helper for direct testing: days until hram for church index
  (func (export "days_until_hram") (param $idx i32) (param $cur_ymd i32) (result i32)
    (local $rec i32)
    (local $y i32)
    (local $m i32)
    (local $d i32)
    (local $cur_jdn i32)
    (local $hj i32)
    (if (i32.or (i32.lt_s (local.get $idx) (i32.const 0)) (i32.ge_s (local.get $idx) (i32.load (i32.const 0x0100))))
      (then (return (i32.const -1))))
    (local.set $rec (i32.add (i32.const 0x1000) (i32.mul (local.get $idx) (i32.const 64))))
    (local.set $y (i32.div_s (local.get $cur_ymd) (i32.const 10000)))
    (local.set $m (i32.rem_s (i32.div_s (local.get $cur_ymd) (i32.const 100)) (i32.const 100)))
    (local.set $d (i32.rem_s (local.get $cur_ymd) (i32.const 100)))
    (local.set $cur_jdn (call $ymd_to_jdn (local.get $y) (local.get $m) (local.get $d)))
    (local.set $hj (call $next_hram_jdn (local.get $rec) (local.get $y) (local.get $cur_jdn)))
    (if (i32.lt_s (local.get $hj) (i32.const 0))
      (then (return (i32.const 999))))
    (i32.sub (local.get $hj) (local.get $cur_jdn)))

  ;; --------------------------------------------------------------------------
  ;; Liturgical & Visiting Status Computation
  ;; Returns: 2 = Liturgy in progress (Sun/Feast), 1 = Open for visiting, 0 = Closed/Outdoor
  ;; --------------------------------------------------------------------------
  (func $compute_open_status (param $rec i32) (param $weekday i32) (param $mins i32) (result i32)
    (local $open_m i32)
    (local $close_m i32)
    (local $lit_s i32)
    (local $lit_e i32)
    (local.set $open_m (i32.load offset=40 (local.get $rec)))
    (local.set $close_m (i32.load offset=44 (local.get $rec)))
    (local.set $lit_s (i32.load offset=48 (local.get $rec)))
    (local.set $lit_e (i32.load offset=52 (local.get $rec)))
    (if (i32.lt_s (local.get $open_m) (i32.const 0))
      (then (return (i32.const 0))))
    ;; Sunday (weekday == 0) Divine Liturgy check
    (if (i32.and (i32.eq (local.get $weekday) (i32.const 0)) (i32.ge_s (local.get $lit_s) (i32.const 0)))
      (then
        (if (i32.and (i32.ge_s (local.get $mins) (local.get $lit_s)) (i32.lt_s (local.get $mins) (local.get $lit_e)))
          (then (return (i32.const 2))))))
    (if (i32.and (i32.ge_s (local.get $mins) (local.get $open_m)) (i32.lt_s (local.get $mins) (local.get $close_m)))
      (then (return (i32.const 1))))
    (i32.const 0))

  (func (export "is_church_open_now") (param $idx i32) (param $weekday i32) (param $mins i32) (result i32)
    (if (i32.or (i32.lt_s (local.get $idx) (i32.const 0)) (i32.ge_s (local.get $idx) (i32.load (i32.const 0x0100))))
      (then (return (i32.const 0))))
    (call $compute_open_status
      (i32.add (i32.const 0x1000) (i32.mul (local.get $idx) (i32.const 64)))
      (local.get $weekday)
      (local.get $mins)))

  ;; Minutes until next Sunday liturgy (or -1 if archaeological/no liturgy)
  (func $compute_next_liturgy_mins (param $rec i32) (param $weekday i32) (param $mins i32) (result i32)
    (local $lit_s i32)
    (local $days_to_sun i32)
    (local.set $lit_s (i32.load offset=48 (local.get $rec)))
    (if (i32.lt_s (local.get $lit_s) (i32.const 0))
      (then (return (i32.const -1))))
    (if (i32.eq (local.get $weekday) (i32.const 0))
      (then
        (if (i32.le_s (local.get $mins) (local.get $lit_s))
          (then (return (i32.sub (local.get $lit_s) (local.get $mins))))
          (else (local.set $days_to_sun (i32.const 7)))))
      (else
        (local.set $days_to_sun (i32.sub (i32.const 7) (local.get $weekday)))))
    (i32.sub (i32.add (i32.mul (local.get $days_to_sun) (i32.const 1440)) (local.get $lit_s)) (local.get $mins)))

  ;; --------------------------------------------------------------------------
  ;; Substring match in folded ASCII linear memory
  ;; --------------------------------------------------------------------------
  (func $contains_query (param $hay_ptr i32) (param $hay_len i32) (param $q_ptr i32) (param $q_len i32) (result i32)
    (local $i i32)
    (local $j i32)
    (local $limit i32)
    (if (i32.le_s (local.get $q_len) (i32.const 0))
      (then (return (i32.const 1))))
    (if (i32.gt_s (local.get $q_len) (local.get $hay_len))
      (then (return (i32.const 0))))
    (local.set $limit (i32.sub (local.get $hay_len) (local.get $q_len)))
    (local.set $i (i32.const 0))
    (block $outer_break
      (loop $outer
        (br_if $outer_break (i32.gt_s (local.get $i) (local.get $limit)))
        (local.set $j (i32.const 0))
        (block $inner_break
          (loop $inner
            (br_if $inner_break (i32.ge_s (local.get $j) (local.get $q_len)))
            (if (i32.ne
                  (i32.load8_u (i32.add (local.get $hay_ptr) (i32.add (local.get $i) (local.get $j))))
                  (i32.load8_u (i32.add (local.get $q_ptr) (local.get $j))))
              (then (br $inner_break)))
            (local.set $j (i32.add (local.get $j) (i32.const 1)))
            (br $inner)))
        (if (i32.eq (local.get $j) (local.get $q_len))
          (then (return (i32.const 1))))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $outer)))
    (i32.const 0))

  ;; --------------------------------------------------------------------------
  ;; Filter & Rank Churches
  ;; sort_mode:
  ;;   0 = smart/distance (by distance_km if has_user_pos, else chronological/order)
  ;;   1 = chronological age (founded_year ascending)
  ;;   2 = upcoming Hram feast day (days_to_hram ascending)
  ;;   3 = liturgical priority (open/liturgy now first, then distance/year)
  ;; Returns count of matched churches written into 0x2000 (stride 32 bytes).
  ;; --------------------------------------------------------------------------
  (func (export "filter_and_rank_churches")
    (param $cat_mask i32)
    (param $has_user_pos i32)
    (param $user_lat f64)
    (param $user_lng f64)
    (param $sort_mode i32)
    (param $cur_ymd i32)
    (param $weekday i32)
    (param $mins_now i32)
    (result i32)
    (local $total i32)
    (local $q_len i32)
    (local $i i32)
    (local $rec i32)
    (local $res_n i32)
    (local $out_p i32)
    (local $y i32)
    (local $m i32)
    (local $d i32)
    (local $cur_jdn i32)
    (local $hj i32)
    (local $dth i32)
    (local $hymd i32)
    (local $dist f64)
    (local $ost i32)
    (local $lit_m i32)
    (local $flags i32)
    (local $j i32)
    (local $p1 i32)
    (local $p2 i32)
    (local $swap i32)
    (local $r1 i32)
    (local $r2 i32)
    (local $tmp_d f64)
    (local $tmp_i i32)

    (local.set $total (i32.load (i32.const 0x0100)))
    (local.set $q_len (i32.load (i32.const 0x0124)))
    (local.set $y (i32.div_s (local.get $cur_ymd) (i32.const 10000)))
    (local.set $m (i32.rem_s (i32.div_s (local.get $cur_ymd) (i32.const 100)) (i32.const 100)))
    (local.set $d (i32.rem_s (local.get $cur_ymd) (i32.const 100)))
    (local.set $cur_jdn (call $ymd_to_jdn (local.get $y) (local.get $m) (local.get $d)))

    (local.set $res_n (i32.const 0))
    (local.set $i (i32.const 0))
    (block $scan_done
      (loop $scan
        (br_if $scan_done (i32.ge_s (local.get $i) (local.get $total)))
        (local.set $rec (i32.add (i32.const 0x1000) (i32.mul (local.get $i) (i32.const 64))))
        (local.set $flags (i32.load offset=24 (local.get $rec)))
        (if (i32.or (i32.eq (local.get $cat_mask) (i32.const 0)) (i32.ne (i32.and (local.get $flags) (local.get $cat_mask)) (i32.const 0)))
          (then
            (if (call $contains_query
                  (i32.load offset=56 (local.get $rec))
                  (i32.load offset=60 (local.get $rec))
                  (i32.const 0x0400)
                  (local.get $q_len))
              (then
                (local.set $dist
                  (if (result f64) (local.get $has_user_pos)
                    (then (call $haversine_km (local.get $user_lat) (local.get $user_lng) (f64.load offset=0 (local.get $rec)) (f64.load offset=8 (local.get $rec))))
                    (else (f64.const -1.0))))
                (local.set $hj (call $next_hram_jdn (local.get $rec) (local.get $y) (local.get $cur_jdn)))
                (if (i32.lt_s (local.get $hj) (i32.const 0))
                  (then
                    (local.set $dth (i32.const 999))
                    (local.set $hymd (i32.const 0)))
                  (else
                    (local.set $dth (i32.sub (local.get $hj) (local.get $cur_jdn)))
                    (local.set $hymd (call $jdn_to_ymd (local.get $hj)))))
                (local.set $ost (call $compute_open_status (local.get $rec) (local.get $weekday) (local.get $mins_now)))
                (local.set $lit_m (call $compute_next_liturgy_mins (local.get $rec) (local.get $weekday) (local.get $mins_now)))

                (local.set $out_p (i32.add (i32.const 0x2000) (i32.mul (local.get $res_n) (i32.const 32))))
                (f64.store offset=0 (local.get $out_p) (local.get $dist))
                (i32.store offset=8 (local.get $out_p) (local.get $i))
                (i32.store offset=12 (local.get $out_p) (local.get $dth))
                (i32.store offset=16 (local.get $out_p) (local.get $hymd))
                (i32.store offset=20 (local.get $out_p) (local.get $ost))
                (i32.store offset=24 (local.get $out_p) (local.get $lit_m))
                (i32.store offset=28 (local.get $out_p) (i32.load offset=20 (local.get $rec)))
                (local.set $res_n (i32.add (local.get $res_n) (i32.const 1)))))))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $scan)))

    ;; In-place selection/insertion sort of 32-byte entries in 0x2000
    (local.set $i (i32.const 1))
    (block $sort_done
      (loop $sort_outer
        (br_if $sort_done (i32.ge_s (local.get $i) (local.get $res_n)))
        (local.set $j (local.get $i))
        (block $ins_done
          (loop $ins_loop
            (br_if $ins_done (i32.le_s (local.get $j) (i32.const 0)))
            (local.set $p1 (i32.add (i32.const 0x2000) (i32.mul (i32.sub (local.get $j) (i32.const 1)) (i32.const 32))))
            (local.set $p2 (i32.add (local.get $p1) (i32.const 32)))
            (local.set $swap (i32.const 0))

            (if (i32.eq (local.get $sort_mode) (i32.const 1))
              (then
                ;; Oldest founded year first
                (local.set $r1 (i32.load offset=28 (local.get $p1)))
                (local.set $r2 (i32.load offset=28 (local.get $p2)))
                (if (i32.gt_s (local.get $r1) (local.get $r2))
                  (then (local.set $swap (i32.const 1)))))
              (else
                (if (i32.eq (local.get $sort_mode) (i32.const 2))
                  (then
                    ;; Closest upcoming Hram first
                    (if (i32.gt_s (i32.load offset=12 (local.get $p1)) (i32.load offset=12 (local.get $p2)))
                      (then (local.set $swap (i32.const 1)))))
                  (else
                    (if (i32.eq (local.get $sort_mode) (i32.const 3))
                      (then
                        ;; Open/liturgy status descending (2 > 1 > 0), tie-break by distance/year
                        (local.set $r1 (i32.load offset=20 (local.get $p1)))
                        (local.set $r2 (i32.load offset=20 (local.get $p2)))
                        (if (i32.lt_s (local.get $r1) (local.get $r2))
                          (then (local.set $swap (i32.const 1)))
                          (else
                            (if (i32.and (i32.eq (local.get $r1) (local.get $r2)) (local.get $has_user_pos))
                              (then
                                (if (f64.gt (f64.load offset=0 (local.get $p1)) (f64.load offset=0 (local.get $p2)))
                                  (then (local.set $swap (i32.const 1)))))))))
                      (else
                        ;; sort_mode == 0: distance if user pos available, else chronological/default
                        (if (local.get $has_user_pos)
                          (then
                            (if (f64.gt (f64.load offset=0 (local.get $p1)) (f64.load offset=0 (local.get $p2)))
                              (then (local.set $swap (i32.const 1))))))))))))

            (br_if $ins_done (i32.eqz (local.get $swap)))
            ;; Swap 32-byte records p1 <-> p2
            (local.set $tmp_d (f64.load offset=0 (local.get $p1)))
            (f64.store offset=0 (local.get $p1) (f64.load offset=0 (local.get $p2)))
            (f64.store offset=0 (local.get $p2) (local.get $tmp_d))

            (local.set $tmp_i (i32.load offset=8 (local.get $p1)))
            (i32.store offset=8 (local.get $p1) (i32.load offset=8 (local.get $p2)))
            (i32.store offset=8 (local.get $p2) (local.get $tmp_i))

            (local.set $tmp_i (i32.load offset=12 (local.get $p1)))
            (i32.store offset=12 (local.get $p1) (i32.load offset=12 (local.get $p2)))
            (i32.store offset=12 (local.get $p2) (local.get $tmp_i))

            (local.set $tmp_i (i32.load offset=16 (local.get $p1)))
            (i32.store offset=16 (local.get $p1) (i32.load offset=16 (local.get $p2)))
            (i32.store offset=16 (local.get $p2) (local.get $tmp_i))

            (local.set $tmp_i (i32.load offset=20 (local.get $p1)))
            (i32.store offset=20 (local.get $p1) (i32.load offset=20 (local.get $p2)))
            (i32.store offset=20 (local.get $p2) (local.get $tmp_i))

            (local.set $tmp_i (i32.load offset=24 (local.get $p1)))
            (i32.store offset=24 (local.get $p1) (i32.load offset=24 (local.get $p2)))
            (i32.store offset=24 (local.get $p2) (local.get $tmp_i))

            (local.set $tmp_i (i32.load offset=28 (local.get $p1)))
            (i32.store offset=28 (local.get $p1) (i32.load offset=28 (local.get $p2)))
            (i32.store offset=28 (local.get $p2) (local.get $tmp_i))

            (local.set $j (i32.sub (local.get $j) (i32.const 1)))
            (br $ins_loop)))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $sort_outer)))

    (i32.store (i32.const 0x0104) (local.get $res_n))
    (local.get $res_n))

  ;; Distance between two church slots or from start point when idx == -1
  (func $stop_dist_km (param $idx_a i32) (param $idx_b i32) (param $start_lat f64) (param $start_lng f64) (result f64)
    (local $la f64)
    (local $lna f64)
    (local $lb f64)
    (local $lnb f64)
    (local $ra i32)
    (local $rb i32)
    (if (i32.lt_s (local.get $idx_a) (i32.const 0))
      (then
        (local.set $la (local.get $start_lat))
        (local.set $lna (local.get $start_lng)))
      (else
        (local.set $ra (i32.add (i32.const 0x1000) (i32.mul (local.get $idx_a) (i32.const 64))))
        (local.set $la (f64.load offset=0 (local.get $ra)))
        (local.set $lna (f64.load offset=8 (local.get $ra)))))
    (local.set $rb (i32.add (i32.const 0x1000) (i32.mul (local.get $idx_b) (i32.const 64))))
    (local.set $lb (f64.load offset=0 (local.get $rb)))
    (local.set $lnb (f64.load offset=8 (local.get $rb)))
    (call $haversine_km (local.get $la) (local.get $lna) (local.get $lb) (local.get $lnb)))

  ;; --------------------------------------------------------------------------
  ;; Sacred Pilgrimage Route Optimizer (Nearest Neighbor + 2-opt TSP in WASM)
  ;; `mask_lo` selects slots 0..31; `mask_hi` selects slots 32..63.
  ;; Writes ordered route stops (24B each) at 0x3400, total_km at 0x0110,
  ;; total_walk_min at 0x0118, returns stop count.
  ;; --------------------------------------------------------------------------
  (func (export "plan_pilgrimage_route")
    (param $start_lat f64)
    (param $start_lng f64)
    (param $mask_lo i32)
    (param $mask_hi i32)
    (result i32)
    (local $total i32)
    (local $n i32)
    (local $i i32)
    (local $j i32)
    (local $bit i32)
    (local $cur_idx i32)
    (local $best_k i32)
    (local $best_d f64)
    (local $cand_d f64)
    (local $k i32)
    (local $improved i32)
    (local $passes i32)
    (local $a_prev i32)
    (local $a i32)
    (local $b i32)
    (local $b_next i32)
    (local $old_d f64)
    (local $new_d f64)
    (local $l i32)
    (local $r i32)
    (local $tmp i32)
    (local $cum_km f64)
    (local $leg_km f64)
    (local $walk_min i32)
    (local $total_min i32)
    (local $stop_p i32)

    (local.set $total (i32.load (i32.const 0x0100)))
    (local.set $n (i32.const 0))
    (local.set $i (i32.const 0))
    (block $collect_done
      (loop $collect
        (br_if $collect_done (i32.ge_s (local.get $i) (local.get $total)))
        (local.set $bit
          (if (result i32) (i32.lt_s (local.get $i) (i32.const 32))
            (then (i32.and (local.get $mask_lo) (i32.shl (i32.const 1) (local.get $i))))
            (else (i32.and (local.get $mask_hi) (i32.shl (i32.const 1) (i32.sub (local.get $i) (i32.const 32)))))))
        (if (i32.ne (local.get $bit) (i32.const 0))
          (then
            (i32.store (i32.add (i32.const 0x3000) (i32.mul (local.get $n) (i32.const 4))) (local.get $i))
            (i32.store (i32.add (i32.const 0x3100) (i32.mul (local.get $n) (i32.const 4))) (i32.const 0))
            (local.set $n (i32.add (local.get $n) (i32.const 1)))))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $collect)))

    (if (i32.eq (local.get $n) (i32.const 0))
      (then
        (i32.store (i32.const 0x0108) (i32.const 0))
        (f64.store (i32.const 0x0110) (f64.const 0.0))
        (i32.store (i32.const 0x0118) (i32.const 0))
        (return (i32.const 0))))

    ;; Step 1: Greedy Nearest-Neighbor construction in 0x3C00
    (local.set $cur_idx (i32.const -1))
    (local.set $i (i32.const 0))
    (block $nn_done
      (loop $nn_outer
        (br_if $nn_done (i32.ge_s (local.get $i) (local.get $n)))
        (local.set $best_k (i32.const -1))
        (local.set $best_d (f64.const 1e12))
        (local.set $k (i32.const 0))
        (block $nn_in_done
          (loop $nn_in
            (br_if $nn_in_done (i32.ge_s (local.get $k) (local.get $n)))
            (if (i32.eqz (i32.load (i32.add (i32.const 0x3100) (i32.mul (local.get $k) (i32.const 4)))))
              (then
                (local.set $cand_d
                  (call $stop_dist_km
                    (local.get $cur_idx)
                    (i32.load (i32.add (i32.const 0x3000) (i32.mul (local.get $k) (i32.const 4))))
                    (local.get $start_lat)
                    (local.get $start_lng)))
                (if (f64.lt (local.get $cand_d) (local.get $best_d))
                  (then
                    (local.set $best_d (local.get $cand_d))
                    (local.set $best_k (local.get $k))))))
            (local.set $k (i32.add (local.get $k) (i32.const 1)))
            (br $nn_in)))
        (i32.store (i32.add (i32.const 0x3100) (i32.mul (local.get $best_k) (i32.const 4))) (i32.const 1))
        (local.set $cur_idx (i32.load (i32.add (i32.const 0x3000) (i32.mul (local.get $best_k) (i32.const 4)))))
        (i32.store (i32.add (i32.const 0x3C00) (i32.mul (local.get $i) (i32.const 4))) (local.get $cur_idx))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $nn_outer)))

    ;; Step 2: 2-opt open-path optimization (preserves anchored start_lat/start_lng)
    (if (i32.ge_s (local.get $n) (i32.const 3))
      (then
        (local.set $passes (i32.const 0))
        (block $opt_done
          (loop $opt_pass
            (br_if $opt_done (i32.ge_s (local.get $passes) (i32.const 24)))
            (local.set $improved (i32.const 0))
            (local.set $i (i32.const 0))
            (block $i_done
              (loop $i_lp
                (br_if $i_done (i32.ge_s (local.get $i) (i32.sub (local.get $n) (i32.const 1))))
                (local.set $j (i32.add (local.get $i) (i32.const 1)))
                (block $j_done
                  (loop $j_lp
                    (br_if $j_done (i32.ge_s (local.get $j) (local.get $n)))
                    (local.set $a_prev
                      (if (result i32) (i32.eq (local.get $i) (i32.const 0))
                        (then (i32.const -1))
                        (else (i32.load (i32.add (i32.const 0x3C00) (i32.mul (i32.sub (local.get $i) (i32.const 1)) (i32.const 4)))))))
                    (local.set $a (i32.load (i32.add (i32.const 0x3C00) (i32.mul (local.get $i) (i32.const 4)))))
                    (local.set $b (i32.load (i32.add (i32.const 0x3C00) (i32.mul (local.get $j) (i32.const 4)))))
                    (local.set $old_d (call $stop_dist_km (local.get $a_prev) (local.get $a) (local.get $start_lat) (local.get $start_lng)))
                    (local.set $new_d (call $stop_dist_km (local.get $a_prev) (local.get $b) (local.get $start_lat) (local.get $start_lng)))
                    (if (i32.lt_s (i32.add (local.get $j) (i32.const 1)) (local.get $n))
                      (then
                        (local.set $b_next (i32.load (i32.add (i32.const 0x3C00) (i32.mul (i32.add (local.get $j) (i32.const 1)) (i32.const 4)))))
                        (local.set $old_d (f64.add (local.get $old_d) (call $stop_dist_km (local.get $b) (local.get $b_next) (local.get $start_lat) (local.get $start_lng))))
                        (local.set $new_d (f64.add (local.get $new_d) (call $stop_dist_km (local.get $a) (local.get $b_next) (local.get $start_lat) (local.get $start_lng))))))
                    (if (f64.lt (f64.add (local.get $new_d) (f64.const 1e-6)) (local.get $old_d))
                      (then
                        ;; Reverse segment [i .. j]
                        (local.set $l (local.get $i))
                        (local.set $r (local.get $j))
                        (block $rev_done
                          (loop $rev_lp
                            (br_if $rev_done (i32.ge_s (local.get $l) (local.get $r)))
                            (local.set $tmp (i32.load (i32.add (i32.const 0x3C00) (i32.mul (local.get $l) (i32.const 4)))))
                            (i32.store
                              (i32.add (i32.const 0x3C00) (i32.mul (local.get $l) (i32.const 4)))
                              (i32.load (i32.add (i32.const 0x3C00) (i32.mul (local.get $r) (i32.const 4)))))
                            (i32.store (i32.add (i32.const 0x3C00) (i32.mul (local.get $r) (i32.const 4))) (local.get $tmp))
                            (local.set $l (i32.add (local.get $l) (i32.const 1)))
                            (local.set $r (i32.sub (local.get $r) (i32.const 1)))
                            (br $rev_lp)))
                        (local.set $improved (i32.const 1))))
                    (local.set $j (i32.add (local.get $j) (i32.const 1)))
                    (br $j_lp)))
                (local.set $i (i32.add (local.get $i) (i32.const 1)))
                (br $i_lp)))
            (br_if $opt_done (i32.eqz (local.get $improved)))
            (local.set $passes (i32.add (local.get $passes) (i32.const 1)))
            (br $opt_pass)))))

    ;; Step 3: Write structured 24-byte route stops to 0x3400
    (local.set $cur_idx (i32.const -1))
    (local.set $cum_km (f64.const 0.0))
    (local.set $total_min (i32.const 0))
    (local.set $i (i32.const 0))
    (block $emit_done
      (loop $emit_lp
        (br_if $emit_done (i32.ge_s (local.get $i) (local.get $n)))
        (local.set $a (i32.load (i32.add (i32.const 0x3C00) (i32.mul (local.get $i) (i32.const 4)))))
        (local.set $leg_km (call $stop_dist_km (local.get $cur_idx) (local.get $a) (local.get $start_lat) (local.get $start_lng)))
        (local.set $cum_km (f64.add (local.get $cum_km) (local.get $leg_km)))
        ;; Walking time at ~4.5 km/h (~13.333 min/km), min 1 min if leg_km > 0.03
        (local.set $walk_min (i32.trunc_f64_s (f64.nearest (f64.mul (local.get $leg_km) (f64.const 13.333333333333334)))))
        (if (i32.and (i32.eq (local.get $walk_min) (i32.const 0)) (f64.gt (local.get $leg_km) (f64.const 0.03)))
          (then (local.set $walk_min (i32.const 1))))
        (local.set $total_min (i32.add (local.get $total_min) (local.get $walk_min)))
        (local.set $stop_p (i32.add (i32.const 0x3400) (i32.mul (local.get $i) (i32.const 24))))
        (f64.store offset=0 (local.get $stop_p) (local.get $leg_km))
        (f64.store offset=8 (local.get $stop_p) (local.get $cum_km))
        (i32.store offset=16 (local.get $stop_p) (local.get $a))
        (i32.store offset=20 (local.get $stop_p) (local.get $walk_min))
        (local.set $cur_idx (local.get $a))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $emit_lp)))

    (i32.store (i32.const 0x0108) (local.get $n))
    (f64.store (i32.const 0x0110) (local.get $cum_km))
    (i32.store (i32.const 0x0118) (local.get $total_min))
    (local.get $n))
)
