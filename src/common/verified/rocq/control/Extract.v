(*
 * Extraction of the executable control-command decision encoding into
 * an OCaml oracle.
 *)

From Stdlib Require Import Extraction ExtrOcamlBasic Arith.PeanoNat Bool.
From SimplerControlCommand Require Import ControlHigh ControlLow.

Extraction Language OCaml.
Set Extraction Output Directory ".".

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun zero succ n -> if n = 0 then zero () else succ (n - 1))".
Extract Inlined Constant Nat.eqb => "(=)".
Extract Inlined Constant Nat.leb => "(<=)".

Extraction "control_low.ml" low_step_fn low_admits.
