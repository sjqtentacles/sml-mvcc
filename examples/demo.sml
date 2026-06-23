(* demo.sml

   A tour of `sml-mvcc`: opens transactions against a pure MVCC store and shows
   snapshot isolation, read-your-writes, first-committer-wins conflict
   detection, and version garbage collection. The output is fully
   deterministic and byte-identical across MLton and Poly/ML -- no clocks, no
   randomness, no threads.

   Build and run with `make example`. *)

structure M = Mvcc

fun line s = print (s ^ "\n")
fun show NONE = "NONE"
  | show (SOME v) = "\"" ^ v ^ "\""

(* Commit k := v as a standalone transaction; returns the new store. *)
fun put s k v =
  let
    val (t, s) = M.begin s
    val s = M.write s t k v
    val (s, _) = M.commit s t
  in s end

val () = line "=== sml-mvcc demo ============================================="
val () = line ""

val () = line "Seed the store: commit account := 100, owner := alice"
val s0 = put (put M.empty "account" "100") "owner" "alice"
val () = line ""

val () = line "Snapshot isolation"
(* Reader R opens a snapshot, then a writer commits a new account value. *)
val (r, s1) = M.begin s0
val () = line ("  R reads account at begin -> " ^ show (M.read s1 r "account"))
val s2 = put s1 "account" "150"
val () = line "  (another transaction commits account := 150)"
val () = line ("  R still reads its snapshot -> " ^ show (M.read s2 r "account"))
val (r2, s3) = M.begin s2
val () = line ("  a fresh reader sees the new value -> " ^ show (M.read s3 r2 "account"))
val () = line ""

val () = line "Read-your-writes"
val (w, s4) = M.begin s3
val s4 = M.write s4 w "account" "999"
val () = line ("  W after buffering account := 999 reads -> " ^ show (M.read s4 w "account"))
val (bystander, s5) = M.begin s4
val () = line ("  a concurrent reader does NOT see the buffer -> " ^ show (M.read s5 bystander "account"))
val () = line ""

val () = line "First-committer-wins conflict"
(* T1 and T2 both snapshot, both write the same key. *)
val (t1, c0) = M.begin s5
val (t2, c1) = M.begin c0
val c2 = M.write c1 t1 "owner" "bob"
val c3 = M.write c2 t2 "owner" "carol"
val (c4, ok1) = M.commit c3 t1
val () = line ("  T1 commits owner := bob -> " ^ Bool.toString ok1)
val (c5, ok2) = M.commit c4 t2
val () = line ("  T2 commits owner := carol -> " ^ Bool.toString ok2 ^ "  (aborted: write-write conflict)")
val (chk, c6) = M.begin c5
val () = line ("  committed owner -> " ^ show (M.read c6 chk "owner"))
val () = line ""

val () = line "Non-conflicting concurrent commits"
val (a, d0) = M.begin c6
val (b, d1) = M.begin d0
val d2 = M.write d1 a "x" "ax"
val d3 = M.write d2 b "y" "by"
val (d4, okA) = M.commit d3 a
val (d5, okB) = M.commit d4 b
val () = line ("  disjoint writers both commit -> " ^ Bool.toString okA ^ ", " ^ Bool.toString okB)
val (q, d6) = M.begin d5
val () = line ("  x -> " ^ show (M.read d6 q "x") ^ ", y -> " ^ show (M.read d6 q "y"))
val () = line ""

val () = line "Garbage collection of old versions"
(* Build several committed versions of a key, hold a mid-history snapshot. *)
val g0 = put (put (put M.empty "k" "v1") "k" "v2") "k" "v2b"
val (held, g1) = M.begin g0
val g2 = put g1 "k" "v3"
val (tip, g3) = M.begin g2
val () = line ("  held snapshot reads -> " ^ show (M.read g3 held "k"))
val () = line ("  tip snapshot reads  -> " ^ show (M.read g3 tip "k"))
val g4 = M.gc g3 tip
val () = line "  (gc reclaims versions no live snapshot can observe)"
val () = line ("  after gc, held still reads -> " ^ show (M.read g4 held "k"))
val () = line ("  after gc, tip still reads  -> " ^ show (M.read g4 tip "k"))
val () = line ""
val () = line "==============================================================="
