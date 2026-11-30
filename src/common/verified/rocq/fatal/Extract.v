(*
 * Extraction of the lifecycle decision functions into an OCaml oracle:
 * the fatal-latch decisions (first-election, completion gate, retry clamp)
 * and the retained-storage decisions (fit, growth admission, free outcome).
 *)

From Stdlib Require Import Extraction ExtrOcamlBasic Arith.PeanoNat.
From SimplerLifecycle Require Import FatalHigh FatalLow RssHigh RssLow.

Extraction Language OCaml.
Set Extraction Output Directory ".".

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun zero succ n -> if n = 0 then zero () else succ (n - 1))".
Extract Inlined Constant Nat.eqb => "(=)".
Extract Inlined Constant Nat.leb => "(<=)".
Extract Inlined Constant negb => "not".

Definition fatal_first_fn (prev : bool) : bool := negb prev.
Definition fatal_complete_fn (fatal_visible : bool) : bool := fatal_visible.
Definition rss_fits_fn (cap bytes : nat) : bool := Nat.leb bytes cap.
Definition rss_pin_fn (rc : nat) : bool := negb (Nat.eqb rc 0).

Extraction "lifecycle_low.ml" fatal_first_fn fatal_complete_fn rss_fits_fn rss_pin_fn.
