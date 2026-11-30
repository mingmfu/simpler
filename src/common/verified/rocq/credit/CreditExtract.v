(*
 * Extraction of the executable CreditCallGate encoding into an OCaml oracle.
 *)

From Stdlib Require Import Extraction ExtrOcamlBasic Arith.PeanoNat.
From SimplerCreditGate Require Import CreditHigh CreditLow.

Extraction Language OCaml.
Set Extraction Output Directory ".".

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun zero succ n -> if n = 0 then zero () else succ (n - 1))".
Extract Inlined Constant Nat.eqb => "(=)".
Extract Inlined Constant Nat.add => "(+)".
Extract Inlined Constant Nat.sub => "(fun a b -> Stdlib.max 0 (a - b))".
Extract Inlined Constant Nat.leb => "(<=)".

Extraction "credit_gate_low.ml" low_step_fn.
