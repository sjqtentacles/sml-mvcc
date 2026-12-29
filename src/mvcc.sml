(* mvcc.sml

   Implementation of `MVCC` as a pure, opaque `Mvcc` structure: a
   multi-version store with snapshot isolation and first-committer-wins
   conflict detection. Everything is Basis-library `int`/`string` values
   threaded through pure helpers, so results are deterministic and identical
   under MLton and Poly/ML. There is no FFI, no wall-clock, no randomness, and
   no mutable state.

   Representation
   --------------
   The store records:

     - `data`: an association list mapping each key to its committed *history*,
       a list of `(commitVersion, value)` pairs kept *descending* by
       commitVersion (newest first). A snapshot read scans from the front and
       takes the first version whose commitVersion is at or below the
       snapshot, so reads are a short prefix walk.

     - `commitVer`: the store's current (latest) commit version, starting at 0.
       Each successful `commit` publishes its writes at `commitVer + 1`.

     - `nextTx`: the next transaction id to hand out; ids are dense and never
       reused.

     - `live`: the live transactions, an association list from `txid` to a
       record holding the transaction's `snapshot` (the commit version it was
       opened at) and its private `writes` (a key -> value association list,
       last-write-wins within the transaction).

   Determinism comes from never depending on iteration order for *answers*:
   reads pick the newest committed version at or before a snapshot, conflict
   detection is a pure comparison against `commitVer`-tagged history, and gc
   keeps a precisely characterised subset of each key's history. *)

structure Mvcc :> MVCC =
struct
  type txid = int

  exception Exhausted

  (* The same bound on every compiler, whatever the width of its `int`. *)
  val maxTx = 2147483647

  (* A live transaction: the version it snapshotted at, and its buffered
     writes (key -> value), newest binding for a key kept at the front. *)
  type txn = { snapshot : int, writes : (string * string) list }

  type t =
    { data      : (string * (int * string) list) list  (* key -> desc history *)
    , commitVer : int
    , nextTx    : int
    , live      : (txid * txn) list }

  val empty : t =
    { data = [], commitVer = 0, nextTx = 1, live = [] }

  (* ---- association-list helpers ---- *)

  fun assoc (xs, key) = Option.map #2 (List.find (fn (k, _) => k = key) xs)

  (* Replace (or insert) the binding for `key`, dropping any prior one. *)
  fun put (xs, key, v) =
    (key, v) :: List.filter (fn (k, _) => k <> key) xs

  fun remove (xs, key) = List.filter (fn (k, _) => k <> key) xs

  (* ---- history reads ---- *)

  (* Newest committed value of a key at or before `snapshot`. The history is
     descending by commitVersion, so the first entry that is in range wins. *)
  fun versionAt (history, snapshot) =
    case List.find (fn (ver, _) => ver <= snapshot) history of
      SOME (_, v) => SOME v
    | NONE => NONE

  fun committedAt (s : t, k, snapshot) =
    case assoc (#data s, k) of
      SOME history => versionAt (history, snapshot)
    | NONE => NONE

  (* ---- begin ---- *)

  fun begin (s : t) : txid * t =
    let
      val tx = #nextTx s
      (* Each successful commit uses up a txid, so this also bounds
         `commitVer`. *)
      val () = if tx >= maxTx then raise Exhausted else ()
      val txn = { snapshot = #commitVer s, writes = [] }
    in
      ( tx
      , { data = #data s
        , commitVer = #commitVer s
        , nextTx = tx + 1
        , live = (tx, txn) :: #live s } )
    end

  (* ---- read ---- *)

  fun read (s : t) (tx : txid) (k : string) : string option =
    case assoc (#live s, tx) of
      SOME { snapshot, writes } =>
        (case assoc (writes, k) of
           SOME v => SOME v                       (* read-your-writes *)
         | NONE => committedAt (s, k, snapshot))  (* else the snapshot *)
    | NONE =>
        (* Unknown / closed txn: a snapshot-only view at the current store. *)
        committedAt (s, k, #commitVer s)

  (* ---- write ---- *)

  fun write (s : t) (tx : txid) (k : string) (v : string) : t =
    case assoc (#live s, tx) of
      NONE => s
    | SOME { snapshot, writes } =>
        let
          val txn' = { snapshot = snapshot, writes = put (writes, k, v) }
        in
          { data = #data s
          , commitVer = #commitVer s
          , nextTx = #nextTx s
          , live = put (#live s, tx, txn') }
        end

  (* ---- commit ---- *)

  (* A key conflicts for a transaction iff its history contains a version
     committed strictly after the transaction's snapshot. *)
  fun keyConflicts (s : t, snapshot, k) =
    case assoc (#data s, k) of
      NONE => false
    | SOME history => List.exists (fn (ver, _) => ver > snapshot) history

  (* Publish (key, value) at `ver`, prepending to that key's descending
     history so the newest version is at the front. *)
  fun publish (data, k, v, ver) =
    let
      val history = case assoc (data, k) of SOME h => h | NONE => []
    in
      put (data, k, (ver, v) :: history)
    end

  fun commit (s : t) (tx : txid) : t * bool =
    case assoc (#live s, tx) of
      NONE => (s, true)                            (* unknown / closed: no-op *)
    | SOME { snapshot, writes } =>
        let
          val conflict =
            List.exists (fn (k, _) => keyConflicts (s, snapshot, k)) writes
        in
          if conflict then
            (* First-committer-wins: abort this transaction. *)
            ( { data = #data s
              , commitVer = #commitVer s
              , nextTx = #nextTx s
              , live = remove (#live s, tx) }
            , false )
          else
            let
              val ver = #commitVer s + 1
              (* Publish in a fixed (reversed) order; the per-key history keeps
                 its own version ordering, so the answer is order-independent. *)
              val data' =
                List.foldl
                  (fn ((k, v), d) => publish (d, k, v, ver))
                  (#data s)
                  writes
            in
              ( { data = data'
                , commitVer = ver
                , nextTx = #nextTx s
                , live = remove (#live s, tx) }
              , true )
            end
        end

  (* ---- abort ---- *)

  fun abort (s : t) (tx : txid) : t =
    { data = #data s
    , commitVer = #commitVer s
    , nextTx = #nextTx s
    , live = remove (#live s, tx) }

  (* ---- gc ---- *)

  (* The set of versions that must survive for a key is exactly:
       - every version each live transaction currently reads (the newest at or
         before that transaction's snapshot), so no live read changes; plus
       - the newest version at or below the low-water snapshot (defined next),
         which transactions begun later may read; plus
       - every version strictly newer than the low-water snapshot among the
         live transactions with id <= `tx`, which is what authorises reclaiming
         the strictly-older ones.
     Equivalently we keep a version iff it is newer than the low-water mark or
     it is the newest version at or below the low-water mark or some live
     snapshot. The newest version of a key therefore always survives, which is
     also what conflict detection relies on. *)

  (* Minimum snapshot over the live transactions selected by `pred`, or NONE
     if none match. *)
  fun minSnapshot (live, pred) =
    List.foldl
      (fn ((id, {snapshot, ...}), acc) =>
         if pred id then
           case acc of
             NONE => SOME snapshot
           | SOME m => SOME (Int.min (m, snapshot))
         else acc)
      NONE
      live

  fun gc (s : t) (tx : txid) : t =
    let
      (* Low-water authorised by transactions at or below `tx`. If none are
         live there, nothing in that group constrains us, so the tip
         (`commitVer`) is the low-water and all older versions are candidates
         for reclamation. *)
      val lowWater =
        case minSnapshot (#live s, fn id => id <= tx) of
          SOME m => m
        | NONE => #commitVer s

      (* The version of `history` at the low-water mark, and for every live
         transaction the exact version it reads, so gc never changes a live
         read regardless of the low-water. *)
      fun versionsRead history =
        List.foldl
          (fn (snapshot, acc) =>
             case List.find (fn (ver, _) => ver <= snapshot) history of
               SOME (ver, _) => if List.exists (fn x => x = ver) acc
                                then acc else ver :: acc
             | NONE => acc)
          []
          (lowWater :: List.map (fn (_, txn : txn) => #snapshot txn) (#live s))

      fun keepHistory history =
        let
          val needed = versionsRead history
        in
          List.filter
            (fn (ver, _) =>
               ver > lowWater orelse List.exists (fn x => x = ver) needed)
            history
        end

      val data' =
        List.foldr
          (fn ((k, history), acc) =>
             case keepHistory history of
               [] => acc
             | h  => (k, h) :: acc)
          []
          (#data s)
    in
      { data = data'
      , commitVer = #commitVer s
      , nextTx = #nextTx s
      , live = #live s }
    end
end
