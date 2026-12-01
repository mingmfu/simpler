From Stdlib Require Import Extraction ExtrOcamlBasic Arith.PeanoNat Bool List.
From SimplerTensorMap Require Import TmHigh TmLow.
Extraction Language OCaml.
Set Extraction Output Directory ".".
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun zero succ n -> if n = 0 then zero () else succ (n - 1))".
Extract Inductive list => list [ "[]" "(::)" ].
Extract Inlined Constant Nat.eqb => "(=)".
Extraction "tm_low.ml" insert_overlay erase_owner.
