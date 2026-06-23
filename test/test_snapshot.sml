(* test_snapshot.sml -- snapshot-isolation reads.

   A transaction captures a snapshot at `begin` and thereafter:
     - never sees writes committed by *other* transactions after that point;
     - always sees its own buffered writes (read-your-writes);
     - falls back to the newest committed version at or before its snapshot for
       keys it has not written. *)

structure SnapshotTests =
struct
  open Support
  structure M = Mvcc

  fun run () =
    let
      val () = Harness.section "empty store reads are NONE"
      val (t0, s0) = M.begin M.empty
      val () = checkRead "read missing key on empty = NONE"
                 (NONE, M.read s0 t0 "k")

      (* Commit an initial value k := v1 via its own transaction. *)
      val (tw, s1) = M.begin M.empty
      val s1 = M.write s1 tw "k" "v1"
      val (s1, ok1) = M.commit s1 tw
      val () = Harness.checkBool "initial commit succeeds" (true, ok1)

      val () = Harness.section "read sees committed snapshot value"
      val (tr, s2) = M.begin s1
      val () = checkRead "reader sees committed v1" (SOME "v1", M.read s2 tr "k")

      val () = Harness.section "snapshot ignores writes committed after begin"
      (* While tr is live, another transaction commits k := v2. *)
      val (tw2, s3) = M.begin s2
      val s3 = M.write s3 tw2 "k" "v2"
      val (s3, ok2) = M.commit s3 tw2
      val () = Harness.checkBool "concurrent commit of new key-version succeeds"
                 (true, ok2)
      (* tr began before that commit, so it must still observe v1. *)
      val () = checkRead "old snapshot still sees v1, not v2"
                 (SOME "v1", M.read s3 tr "k")
      (* A fresh transaction opened now sees the new value. *)
      val (tr2, s4) = M.begin s3
      val () = checkRead "fresh snapshot sees v2" (SOME "v2", M.read s4 tr2 "k")

      val () = Harness.section "read-your-writes: own buffered writes are visible"
      val (tx, s5) = M.begin s4
      val () = checkRead "before write, sees committed v2"
                 (SOME "v2", M.read s5 tx "k")
      val s5 = M.write s5 tx "k" "mine"
      val () = checkRead "after write, sees own buffered value"
                 (SOME "mine", M.read s5 tx "k")
      (* Buffered writes are private: a concurrent reader does not see them. *)
      val (other, s6) = M.begin s5
      val () = checkRead "concurrent reader does not see buffered write"
                 (SOME "v2", M.read s6 other "k")
      (* Re-buffering the same key overwrites the earlier buffered value. *)
      val s6 = M.write s6 tx "k" "mine2"
      val () = checkRead "later buffered write overwrites earlier"
                 (SOME "mine2", M.read s6 tx "k")

      val () = Harness.section "buffered write to a brand-new key"
      val (tn, s7) = M.begin s6
      val () = checkRead "new key absent before write" (NONE, M.read s7 tn "fresh")
      val s7 = M.write s7 tn "fresh" "hello"
      val () = checkRead "new key visible to its writer after write"
                 (SOME "hello", M.read s7 tn "fresh")
      val (tn2, s8) = M.begin s7
      val () = checkRead "new key invisible to others pre-commit"
                 (NONE, M.read s8 tn2 "fresh")

      val () = Harness.section "multiple keys are independent in a snapshot"
      val (tm, sa) = M.begin M.empty
      val sa = M.write sa tm "a" "1"
      val sa = M.write sa tm "b" "2"
      val (sa, okm) = M.commit sa tm
      val () = Harness.checkBool "multi-key commit succeeds" (true, okm)
      val (tm2, sb) = M.begin sa
      val () = checkRead "key a = 1" (SOME "1", M.read sb tm2 "a")
      val () = checkRead "key b = 2" (SOME "2", M.read sb tm2 "b")
      val () = checkRead "key c absent" (NONE, M.read sb tm2 "c")
    in
      ()
    end
end
