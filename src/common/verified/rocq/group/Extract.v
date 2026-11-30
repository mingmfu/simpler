(*
 * Extraction of the executable group-rendezvous decision encoding into an
 * OCaml oracle.
 *)

From Stdlib Require Import Extraction ExtrOcamlBasic Arith.PeanoNat Bool.
From SimplerGroupMailbox Require Import GroupHigh GroupLow.

Extraction Language OCaml.
Set Extraction Output Directory ".".

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun zero succ n -> if n = 0 then zero () else succ (n - 1))".
Extract Inlined Constant Nat.eqb => "(=)".
Extract Inlined Constant Nat.leb => "(<=)".
Extract Inlined Constant Nat.ltb => "(<)".

Extraction "group_low.ml" low_step_fn.
