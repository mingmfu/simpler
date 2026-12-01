From Stdlib Require Import Extraction ExtrOcamlBasic Arith.PeanoNat Bool.
From SimplerTransportCredit Require Import TpHigh TpLow.
Extraction Language OCaml.
Set Extraction Output Directory ".".
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun zero succ n -> if n = 0 then zero () else succ (n - 1))".
Extract Inlined Constant Nat.eqb => "(=)".
Extract Inlined Constant Nat.leb => "(<=)".
Extract Inlined Constant Nat.ltb => "(<)".
Extraction "tp_low.ml" low_step_fn.
