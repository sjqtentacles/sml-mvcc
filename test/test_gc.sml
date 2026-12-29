(* test_gc.sml -- garbage collection of unreachable versions.

   `gc s tx` drops committed versions that no live snapshot at or below `tx`
   can ever observe again. The externally observable contract is:

     - every still-live transaction (and every fresh transaction begun after
       gc) reads exactly the same values it would have read without gc;
     - gc is idempotent and order-independent;
     - reclaiming history never resurrects an old value for a newer snapshot
       nor loses a value a live snapshot still depends on.

   Because the store is opaque we verify gc through reads: we build a key with
   several committed versions, hold a transaction whose snapshot sits in the
   middle of that history, run gc, and assert that every read is unchanged. *)

structure GcTests =
struct
  open Support
  structure M = Mvcc

  (* Commit k := v as a standalone transaction, returning the new store. *)
  fun put s k v =
    let
      val (t, s) = M.begin s
      val s = M.write s t k v
      val (s, _) = M.commit s t
    in s end

  fun run () =
    let
      val () = Harness.section "gc preserves values visible to a live snapshot"
      (* Build history k: v1, v2, v3. *)
      val s = put M.empty "k" "v1"
      val s = put s "k" "v2"
      (* Hold a transaction snapshotted between v2 and v3. *)
      val (held, s) = M.begin s
      val s = put s "k" "v3"
      (* Fresh reader sees the newest, held reader sees its snapshot (v2). *)
      val (fresh, s) = M.begin s
      val () = checkRead "held snapshot sees v2 before gc"
                 (SOME "v2", M.read s held "k")
      val () = checkRead "fresh snapshot sees v3 before gc"
                 (SOME "v3", M.read s fresh "k")
      (* gc against the highest live txid: must keep v2 (held still needs it)
         and v3, but may reclaim v1. *)
      val s = M.gc s fresh
      val () = checkRead "held snapshot still sees v2 after gc"
                 (SOME "v2", M.read s held "k")
      val () = checkRead "fresh snapshot still sees v3 after gc"
                 (SOME "v3", M.read s fresh "k")

      val () = Harness.section "gc is idempotent"
      val s2 = M.gc s fresh
      val () = checkRead "held read unchanged after second gc"
                 (SOME "v2", M.read s2 held "k")
      val () = checkRead "fresh read unchanged after second gc"
                 (SOME "v3", M.read s2 fresh "k")

      val () = Harness.section "gc with no live transactions keeps only the tip"
      (* Build a multi-version key with every transaction committed/closed. *)
      val r = put M.empty "k" "a"
      val r = put r "k" "b"
      val r = put r "k" "c"
      (* No live transactions remain; gc against a large txid may collapse
         history to the newest version. A subsequent reader still sees "c". *)
      val (probe, r) = M.begin r
      val r = M.gc r probe
      val () = checkRead "newest value survives gc with no older live snapshot"
                 (SOME "c", M.read r probe "k")
      (* And a brand-new reader after gc also sees the tip. *)
      val (probe2, r) = M.begin r
      val () = checkRead "post-gc fresh reader sees tip"
                 (SOME "c", M.read r probe2 "k")

      val () = Harness.section "gc preserves multiple keys independently"
      val m = put M.empty "a" "a1"
      val m = put m "b" "b1"
      val m = put m "a" "a2"
      val (hold2, m) = M.begin m          (* snapshot sees a2, b1 *)
      val m = put m "a" "a3"
      val m = put m "b" "b2"
      val (now, m) = M.begin m            (* snapshot sees a3, b2 *)
      val m = M.gc m now
      val () = checkRead "held still sees a2 after gc" (SOME "a2", M.read m hold2 "a")
      val () = checkRead "held still sees b1 after gc" (SOME "b1", M.read m hold2 "b")
      val () = checkRead "now sees a3 after gc" (SOME "a3", M.read m now "a")
      val () = checkRead "now sees b2 after gc" (SOME "b2", M.read m now "b")

      val () = Harness.section "gc respects the txid low-water mark"
      (* An older live transaction below `tx` must still be honored: gc tx only
         reclaims what is invisible to *all* live snapshots with id <= tx. *)
      val w = put M.empty "k" "u1"
      val (oldTx, w) = M.begin w          (* low-water snapshot: sees u1 *)
      val w = put w "k" "u2"
      val w = put w "k" "u3"
      val (newTx, w) = M.begin w          (* sees u3 *)
      (* gc against newTx must still preserve u1 for oldTx. *)
      val w = M.gc w newTx
      val () = checkRead "old low-water txn still sees u1"
                 (SOME "u1", M.read w oldTx "k")
      val () = checkRead "new txn still sees u3"
                 (SOME "u3", M.read w newTx "k")

      val () = Harness.section "gc on an idle store keeps the newest version"
      val i = M.gc (put M.empty "k" "a") 1
      val (it, i) = M.begin i
      val () = checkRead "single version survives" (SOME "a", M.read i it "k")
      val i = put (put (put M.empty "k" "a") "j" "x") "k" "b"
      val i = M.gc i 1000
      val (it, i) = M.begin i
      val () = checkRead "tip of two versions survives"
                 (SOME "b", M.read i it "k")
      val () = checkRead "other key survives" (SOME "x", M.read i it "j")
      val i = M.gc (M.gc (M.abort i it) 0) 0
      val () = checkRead "still there after repeated gc"
                 (SOME "b", M.read i 0 "k")

      val () = Harness.section "gc when every live transaction is above tx"
      val h = put M.empty "k" "a"
      val (high, h) = M.begin h           (* txid 2, sees a *)
      val h = put h "k" "b"
      val h = M.gc h 1
      val () = checkRead "live txn above tx still sees a"
                 (SOME "a", M.read h high "k")
      val (later, h) = M.begin h
      val () = checkRead "later txn sees b" (SOME "b", M.read h later "k")
      (* the version that makes `high` conflict must not be reclaimed *)
      val h = M.write h high "k" "lost"
      val (h, ok) = M.commit h high
      val () = Harness.checkBool "conflict is still detected" (false, ok)
      val () = checkRead "committed value is not overwritten"
                 (SOME "b", M.read h 0 "k")
      val h = M.gc h 1000                 (* `later` alone holds b *)
      val () = checkRead "b survives gc below its reader"
                 (SOME "b", M.read h later "k")
    in
      ()
    end
end
