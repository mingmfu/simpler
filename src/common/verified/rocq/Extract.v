(*
 * Extraction of the executable Low encoding into an OCaml oracle.
 *
 * The oracle replays a caller-supplied action sequence through
 * low_step_fn and observes (state, code) pairs; the reservation compare
 * machinery runs the same sequence against delivered implementations.
 *)

From Stdlib Require Import Extraction ExtrOcamlBasic Arith.PeanoNat.
From SimplerCompletionGate Require Import High Low.

Extraction Language OCaml.
Set Extraction Output Directory ".".

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun zero succ n -> if n = 0 then zero () else succ (n - 1))".
Extract Inlined Constant Nat.eqb => "(=)".
Extract Inlined Constant Nat.add => "(+)".
Extract Inlined Constant Nat.sub => "(fun a b -> Stdlib.max 0 (a - b))".

Extraction "completion_gate_low.ml" low_step_fn.
