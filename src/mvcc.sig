(* mvcc.sig

   A small, pure multi-version concurrency control (MVCC) store with snapshot
   isolation. Keys and values are strings; the entire store is a single
   immutable value threaded through pure functions, so there is no FFI, no
   wall-clock, no ambient randomness, and no threads. The same sequence of
   operations always produces the same store, byte-identically under MLton and
   Poly/ML.

   Model
   -----
   The store keeps, for every key, the full history of committed *versions*,
   each tagged with the monotonically increasing commit version at which it
   became visible. A transaction is opened with `begin`, which captures a
   *snapshot* equal to the store's current commit version. Within that
   transaction:

     - `read` sees the snapshot (the newest committed version of a key at or
       before the snapshot) overlaid with the transaction's own buffered
       writes -- so a transaction always reads its own writes, but never sees
       writes committed by *other* transactions after it began.

     - `write` buffers a key/value in the transaction's private write set; it
       does not become visible to anyone (not even via the snapshot of other
       live transactions) until the transaction commits.

   Concurrency control is *first-committer-wins*: at `commit`, if any key in
   the transaction's write set has a committed version newer than the
   transaction's snapshot (i.e. some other transaction committed that key in
   the meantime), the commit fails and the store is returned unchanged with
   `false`. Otherwise every buffered write is published atomically at a fresh
   commit version and the commit succeeds with `true`.

   Conventions
   -----------
     - `txid`s are dense, monotonically increasing `int`s handed out by
       `begin`. They are never reused.
     - Operating on an unknown, committed, or aborted `txid` (via `read`,
       `write`, `commit`, or `abort`) is a no-op of the appropriate shape: a
       read returns the snapshot-only view at the current store, a write or
       abort returns the store unchanged, and a commit returns `(store, true)`
       with nothing published.
     - All ordering is deterministic and independent of insertion order. *)

signature MVCC =
sig
  (* The store. Abstract: build it from `empty` and the transaction ops. *)
  type t

  (* Transaction identifier, handed out by `begin`. *)
  type txid = int

  (* Raised by `begin` once every txid below `Int.maxInt` has been handed out:
     after 2147483646 transactions where `int` has 32 bits (MLton's default),
     and practically never on Poly/ML. *)
  exception Exhausted

  (* The empty store: no keys, no history, no live transactions, commit
     version 0. *)
  val empty : t

  (* `begin s` opens a new transaction against `s`, capturing a snapshot at the
     store's current commit version. Returns the fresh `txid` and the updated
     store that now tracks the live transaction. Raises `Exhausted` when no txid
     is left. *)
  val begin : t -> txid * t

  (* `read s tx k` is the value of key `k` as seen by transaction `tx`: the
     transaction's own buffered write for `k` if it has one, otherwise the
     newest committed version of `k` at or before `tx`'s snapshot, otherwise
     `NONE`. *)
  val read : t -> txid -> string -> string option

  (* `write s tx k v` buffers the write `k := v` in transaction `tx`'s private
     write set and returns the updated store. The write is invisible to all
     other transactions until `tx` commits. A later buffered write to the same
     key in the same transaction overwrites the earlier one. *)
  val write : t -> txid -> string -> string -> t

  (* `commit s tx` attempts to publish transaction `tx`'s buffered writes.
     First-committer-wins: if any key in `tx`'s write set has been committed by
     another transaction at a version newer than `tx`'s snapshot, the commit
     fails -- the returned store drops `tx` (it is aborted) and the boolean is
     `false`. Otherwise all writes are published atomically at a new commit
     version and the boolean is `true`. *)
  val commit : t -> txid -> t * bool

  (* `abort s tx` discards transaction `tx` and all of its buffered writes,
     returning the updated store. Aborting an unknown transaction is a no-op. *)
  val abort : t -> txid -> t

  (* `gc s tx` reclaims committed versions that can no longer be observed by
     any live snapshot whose owning transaction has id at or below `tx` (if
     there is none, the low-water snapshot is the current commit version). For
     each key it keeps every version newer than that low-water snapshot plus
     the single newest version at or below it (the one such snapshots still
     read), discarding strictly older versions that no live transaction reads.
     Reads of every live transaction and of every transaction begun later, and
     the outcome of later commits, are preserved exactly. *)
  val gc : t -> txid -> t
end
