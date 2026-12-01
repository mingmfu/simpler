(* Low-level encoding: the same predicates over explicit entry lists. *)

From Stdlib Require Import Arith.PeanoNat Lia List.
Import ListNotations.
From SimplerTensorMap Require Import TmHigh.

Definition low_keep (covered : bool) : bool := negb covered.
Definition low_erase (same : bool) : bool := same.
Definition low_drop (len : nat) : bool := Nat.eqb len 0.

Theorem low_agrees_with_high : forall (covered same : bool) (len : nat),
  low_keep covered = keep_on_insert covered
  /\ low_erase same = erase_on_match same
  /\ low_drop len = drop_empty_bucket len.
Proof.
  intros covered same len; unfold low_keep, low_erase, low_drop,
    keep_on_insert, erase_on_match, drop_empty_bucket; repeat split; reflexivity.
Qed.

Theorem low_erase_keeps_outer : forall (l : list (nat * bool)) (owner : nat),
  length (filter (fun e => negb (low_erase (Nat.eqb (fst e) owner))) l)
  = length (filter (fun e => negb (fst e =? owner)) l).
Proof.
  intros l owner; induction l as [| [p c] tl IH]; simpl.
  - reflexivity.
  - destruct (Nat.eqb_spec p owner); simpl; [exact IH | rewrite IH; reflexivity].
Qed.

(* Executable encoding for the extraction oracle: given an entry list of
   (producer, overlap-code) and a write with an overlap code, produce the
   survivor list. *)
Definition insert_overlay (entries : list (nat * nat)) (code : nat) : list (nat * nat) :=
  filter (fun e => negb (Nat.eqb (snd e) 2))%bool entries ++ [(0, code)].

Definition erase_owner (entries : list (nat * nat)) (owner : nat) : list (nat * nat) :=
  filter (fun e => negb (Nat.eqb (fst e) owner))%bool entries.
