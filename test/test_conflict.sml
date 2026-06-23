(* test_conflict.sml -- first-committer-wins write-write conflict detection.

   Two transactions that take overlapping snapshots and then both write the
   same key race at commit: the first to commit wins, the second is aborted
   (commit returns false) because the key was committed at a version newer than
   its snapshot. Transactions writing *disjoint* keys never conflict, so both
   commits succeed. *)

structure ConflictTests =
struct
  open Support
  structure M = Mvcc

  (* Seed a store with k := v0 committed, returning the store. *)
  fun seeded () =
    let
      val (t, s) = M.begin M.empty
      val s = M.write s t "k" "v0"
      val (s, _) = M.commit s t
    in s end

  fun run () =
    let
      val () = Harness.section "write-write conflict: first committer wins"
      val base = seeded ()
      (* T1 and T2 both snapshot at the same commit version. *)
      val (t1, s) = M.begin base
      val (t2, s) = M.begin s
      val s = M.write s t1 "k" "from-t1"
      val s = M.write s t2 "k" "from-t2"
      (* T1 commits first and succeeds. *)
      val (s, ok1) = M.commit s t1
      val () = Harness.checkBool "first committer (t1) succeeds" (true, ok1)
      (* T2 now conflicts: k was committed after t2's snapshot -> abort. *)
      val (s, ok2) = M.commit s t2
      val () = Harness.checkBool "second committer (t2) aborts" (false, ok2)
      (* The winning value is the one published by T1. *)
      val (tr, s) = M.begin s
      val () = checkRead "committed value is t1's" (SOME "from-t1", M.read s tr "k")

      val () = Harness.section "aborted committer leaves no trace"
      (* After t2's failed commit it is gone; committing it again is a no-op. *)
      val (s, ok2b) = M.commit s t2
      val () = Harness.checkBool "re-committing aborted txn is a no-op (true)"
                 (true, ok2b)
      val (tr2, s) = M.begin s
      val () = checkRead "value still t1's after no-op commit"
                 (SOME "from-t1", M.read s tr2 "k")

      val () = Harness.section "non-conflicting concurrent commits both succeed"
      val base2 = seeded ()
      val (a, s) = M.begin base2
      val (b, s) = M.begin s
      (* Disjoint write sets: a writes "x", b writes "y". *)
      val s = M.write s a "x" "ax"
      val s = M.write s b "y" "by"
      val (s, okA) = M.commit s a
      val () = Harness.checkBool "first disjoint commit succeeds" (true, okA)
      val (s, okB) = M.commit s b
      val () = Harness.checkBool "second disjoint commit succeeds" (true, okB)
      val (tr3, s) = M.begin s
      val () = checkRead "x present" (SOME "ax", M.read s tr3 "x")
      val () = checkRead "y present" (SOME "by", M.read s tr3 "y")

      val () = Harness.section "no conflict when the loser re-snapshots"
      val base3 = seeded ()
      val (w1, s) = M.begin base3
      val s = M.write s w1 "k" "w1"
      val (s, _) = M.commit s w1
      (* A transaction begun *after* w1 committed sees the new version, so its
         own write does not conflict. *)
      val (w2, s) = M.begin s
      val s = M.write s w2 "k" "w2"
      val (s, okW2) = M.commit s w2
      val () = Harness.checkBool "later snapshot writer does not conflict"
                 (true, okW2)
      val (tr4, s) = M.begin s
      val () = checkRead "value advanced to w2" (SOME "w2", M.read s tr4 "k")

      val () = Harness.section "conflict only on actually-written keys"
      (* Reader of a key another txn rewrote does NOT conflict if it never
         wrote that key itself; only write-write overlaps abort. *)
      val base4 = seeded ()
      val (r, s) = M.begin base4
      val (m, s) = M.begin s
      (* r writes a different key; m rewrites "k". *)
      val s = M.write s r "other" "ro"
      val s = M.write s m "k" "mk"
      val (s, okM) = M.commit s m
      val () = Harness.checkBool "m commits k" (true, okM)
      val (s, okR) = M.commit s r
      val () = Harness.checkBool "r (disjoint write set) still commits"
                 (true, okR)

      val () = Harness.section "empty write set always commits"
      val base5 = seeded ()
      val (e1, s) = M.begin base5
      val (e2, s) = M.begin s
      (* e2 rewrites k; e1 writes nothing. *)
      val s = M.write s e2 "k" "e2"
      val (s, _) = M.commit s e2
      val (s, okE1) = M.commit s e1
      val () = Harness.checkBool "read-only txn commits despite concurrent write"
                 (true, okE1)
    in
      ()
    end
end
