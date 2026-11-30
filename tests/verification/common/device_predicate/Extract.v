From Stdlib Require Import Extraction ExtrOcamlBasic.
From SimplerDevicePredicate Require Import Low.
Extraction Language OCaml.
Set Extraction Output Directory ".".
Extraction "predicate_low.ml" addr.
