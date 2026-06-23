(* support.sml -- shared helpers for the sml-mvcc tests.

   The store answers are exact `string option` values and booleans, so
   comparisons use the harness's structural `checkEq`/`checkBool` rather than
   any epsilon: there is no floating point anywhere in this library. The
   helpers here only add a readable check for `string option` reads and a
   couple of tiny shorthands so the per-suite files stay focused on the MVCC
   semantics they exercise. *)

structure Support =
struct
  structure M = Mvcc

  (* A readable equality check over `string option` read results. Rendered as
     a string comparison so a failure prints the differing values. *)
  fun optStr NONE = "NONE"
    | optStr (SOME s) = "SOME \"" ^ s ^ "\""

  fun checkRead name (expected : string option, actual : string option) =
    Harness.checkString name (optStr expected, optStr actual)
end
