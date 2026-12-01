From Stdlib Require Import Extraction ExtrOcamlBasic Arith.PeanoNat Bool List.
From SimplerModuleCache Require Import McHigh McLow.
Extraction Language OCaml.
Set Extraction Output Directory ".".
Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun zero succ n -> if n = 0 then zero () else succ (n - 1))".
Extract Inductive bool => bool [ "true" "false" ].
Extract Inductive prod => "( * )" [ "" ].
Extract Inductive list => list [ "[]" "(::)" ].
Extract Inlined Constant Nat.eqb => "(=)".
Extract Inlined Constant fst => "fst".
Extract Inlined Constant snd => "snd".
Extract Inlined Constant List.filter => "List.filter".
Extraction "mc_low.ml" cache_load cache_prune.
