(*
 * Extraction of the executable mailbox decision encoding into an OCaml
 * oracle. The Low machine's pops and claims replay caller-supplied action
 * sequences; the oracle observes (head, tail, decision) triples.
 *)

From Stdlib Require Import Extraction ExtrOcamlBasic Arith.PeanoNat.
From SimplerMailbox Require Import MailboxHigh MailboxLow.

Extraction Language OCaml.
Set Extraction Output Directory ".".

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ]
  "(fun zero succ n -> if n = 0 then zero () else succ (n - 1))".
Extract Inlined Constant Nat.eqb => "(=)".
Extract Inlined Constant Nat.add => "(+)".
Extract Inlined Constant Nat.sub => "(fun a b -> Stdlib.max 0 (a - b))".

Extraction "mailbox_low.ml" low_step_fn.
