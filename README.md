# sml-mvcc

[![CI](https://github.com/sjqtentacles/sml-mvcc/actions/workflows/ci.yml/badge.svg)](https://github.com/sjqtentacles/sml-mvcc/actions/workflows/ci.yml)

A multi-version concurrency control (MVCC) store with **snapshot isolation** in
pure Standard ML — the whole store is a single immutable value threaded through
pure functions. Transactions open against a snapshot, read their own buffered
writes, and commit under **first-committer-wins** conflict detection; old
versions are reclaimed with an explicit `gc`. No FFI, no external dependencies,
and **deterministic**, byte-identically under both
[MLton](http://mlton.org/) and [Poly/ML](https://www.polyml.org/).

## Status

- 54 assertions, green on MLton and Poly/ML.
- Basis library only; no vendored dependencies, builds standalone.
- Pure and deterministic across compilers: no FFI, no wall-clock, no ambient
  randomness, no threads. The same sequence of operations always yields the
  same store, and every read is byte-identical across runs and compilers.

## Install

With [`smlpkg`](https://github.com/diku-dk/smlpkg):

```
smlpkg add github.com/sjqtentacles/sml-mvcc
smlpkg sync
```

Include the MLB from your own:

```
local
  $(SML_LIB)/basis/basis.mlb
  lib/github.com/sjqtentacles/sml-mvcc/... (via smlpkg)
in
  ...
end
```

This brings `structure Mvcc` into scope.

## Quick start

```sml
(* commit an initial value via its own transaction *)
fun put s k v =
  let
    val (t, s) = Mvcc.begin s
    val s = Mvcc.write s t k v
    val (s, _) = Mvcc.commit s t
  in s end

val store = put Mvcc.empty "account" "100"

(* snapshot isolation: a reader never sees writes committed after it began *)
val (r, store)  = Mvcc.begin store
val before      = Mvcc.read store r "account"   (* SOME "100" *)
val store       = put store "account" "150"      (* another txn commits *)
val stillBefore = Mvcc.read store r "account"   (* SOME "100" — snapshot *)
val (r2, store) = Mvcc.begin store
val now         = Mvcc.read store r2 "account"  (* SOME "150" — fresh *)

(* read-your-writes: a txn sees its own buffered writes immediately *)
val (w, store) = Mvcc.begin store
val store      = Mvcc.write store w "account" "999"
val mine       = Mvcc.read store w "account"    (* SOME "999" *)

(* first-committer-wins: the second writer of a key aborts *)
val (t1, store) = Mvcc.begin store
val (t2, store) = Mvcc.begin store
val store       = Mvcc.write store t1 "k" "from-t1"
val store       = Mvcc.write store t2 "k" "from-t2"
val (store, a)  = Mvcc.commit store t1           (* a = true  *)
val (store, b)  = Mvcc.commit store t2           (* b = false — conflict *)
```

## API (`signature MVCC`)

```sml
(* the store (abstract) and transaction ids *)
type t
type txid = int
exception Exhausted                                 (* no txid left                 *)

val empty  : t
val begin  : t -> txid * t                          (* snapshot at current version *)
val read   : t -> txid -> string -> string option   (* snapshot + own writes        *)
val write  : t -> txid -> string -> string -> t      (* buffer a private write       *)
val commit : t -> txid -> t * bool                   (* publish; false on conflict   *)
val abort  : t -> txid -> t                          (* discard buffered writes      *)
val gc     : t -> txid -> t                          (* reclaim unreachable versions *)
```

### Semantics

- **Keys and values are strings.** The store keeps, per key, the full history
  of committed versions, each tagged with the commit version at which it became
  visible.
- **`begin`** captures a *snapshot* equal to the store's current commit version
  and hands out a dense, never-reused `txid`. It raises `Exhausted` once
  the txids below `Int.maxInt` are used up: after 2,147,483,646 transactions
  with MLton's default 32-bit `int`, practically never on Poly/ML.
- **`read`** returns the transaction's own buffered write for the key if it has
  one (read-your-writes), otherwise the newest committed version at or before
  its snapshot, otherwise `NONE`. A read therefore never observes writes
  committed by *other* transactions after this one began.
- **`write`** buffers `k := v` privately; it is invisible to everyone else
  until commit, and a later buffered write to the same key overwrites the
  earlier one.
- **`commit`** is *first-committer-wins*: if any key in the transaction's write
  set was committed by another transaction at a version newer than this
  transaction's snapshot, the commit fails (`false`) and the transaction is
  aborted; otherwise all writes are published atomically at a fresh commit
  version (`true`). An empty write set always commits.
- **`abort`** discards the transaction and its buffered writes.
- **`gc s tx`** drops committed versions that no live snapshot whose owning
  transaction has id at or below `tx` can ever observe again, while preserving
  every value any live transaction still reads and the newest version of every
  key. It is idempotent.
- Operating on an unknown, committed, or aborted `txid` is a no-op of the
  appropriate shape: `read` returns the current snapshot view, `write`/`abort`
  return the store unchanged, and `commit` returns `(store, true)` publishing
  nothing.

## Build & test

```
make test        # MLton
make test-poly   # Poly/ML
make all-tests   # both
make example     # build + run examples/demo.sml
make clean
```

Both compilers run the same strict-TDD suite (54 assertions): snapshot reads
ignore writes committed after `begin`, transactions see their own buffered
writes, write-write conflicts abort the second committer while disjoint commits
both succeed, and `gc` reclaims old versions while preserving every value a
live snapshot still depends on.

## Example

`make example` opens transactions against a store and prints deterministic
results (byte-identical under MLton and Poly/ML):

```
=== sml-mvcc demo =============================================

Seed the store: commit account := 100, owner := alice

Snapshot isolation
  R reads account at begin -> "100"
  (another transaction commits account := 150)
  R still reads its snapshot -> "100"
  a fresh reader sees the new value -> "150"

Read-your-writes
  W after buffering account := 999 reads -> "999"
  a concurrent reader does NOT see the buffer -> "150"

First-committer-wins conflict
  T1 commits owner := bob -> true
  T2 commits owner := carol -> false  (aborted: write-write conflict)
  committed owner -> "bob"

Non-conflicting concurrent commits
  disjoint writers both commit -> true, true
  x -> "ax", y -> "by"

Garbage collection of old versions
  held snapshot reads -> "v2b"
  tip snapshot reads  -> "v3"
  (gc reclaims versions no live snapshot can observe)
  after gc, held still reads -> "v2b"
  after gc, tip still reads  -> "v3"

===============================================================
```

### Poly/ML note

CI builds Poly/ML 5.9.1 from source rather than using the Ubuntu package
(Poly/ML 5.7.1), whose X86 code generator can crash on some inputs. See
`.github/workflows/ci.yml`.

## License

MIT — see [LICENSE](LICENSE).
