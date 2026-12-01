(* The tensor-map overlay bookkeeping: the survivor rule on insert, the
   owner-scoped erase and the bucket drop. *)

From Stdlib Require Import Arith.PeanoNat Lia List.
Import ListNotations.

(* An entry: (producer, whether the new write covers it whole). *)
Definition keep_on_insert (covered : bool) : bool := negb covered.
Definition erase_on_match (same : bool) : bool := same.
Definition report_on_overlap (none : bool) : bool := negb none.
Definition drop_empty_bucket (len : nat) : bool := Nat.eqb len 0.

(* 1. The survivor rule: exactly the not-wholly-covered entries survive. *)
Lemma survivors_are_uncovered : forall (l : list (nat * bool)),
  filter (fun e => keep_on_insert (snd e)) l
  = filter (fun e => negb (snd e)) l.
Proof.
  intros l; induction l as [| [p c] tl IH]; simpl.
  - reflexivity.
  - destruct c; simpl; [rewrite IH; reflexivity | rewrite IH; reflexivity].
Qed.

(* 2. The count identity: survivors + covered = total, so the resize never
   invents or loses an entry. *)
Lemma survivor_count : forall (l : list (nat * bool)),
  length (filter (fun e => keep_on_insert (snd e)) l)
  + length (filter (fun e => snd e) l) = length l.
Proof.
  intros l; induction l as [| [p c] tl IH]; simpl.
  - reflexivity.
  - destruct c; simpl; lia.
Qed.

(* 3. The erase removes exactly the owner's entries. *)
Lemma erase_removes_owner_only : forall (l : list (nat * bool)) (owner : nat),
  Forall (fun e => fst e <> owner) (filter (fun e => negb (erase_on_match (Nat.eqb (fst e) owner))) l).
Proof.
  intros l owner; induction l as [| [p c] tl IH]; simpl.
  - constructor.
  - destruct (Nat.eqb_spec p owner) as [Heq | Hne]; simpl.
    + (* the owner's entry is filtered out *) exact IH.
    + constructor; [exact Hne | exact IH].
Qed.

(* 4. The bucket drop happens exactly at zero remaining. *)
Lemma bucket_dropped_iff_zero : forall n,
  drop_empty_bucket n = true <-> n = 0.
Proof.
  intros n; unfold drop_empty_bucket; split.
  - intros H; apply Nat.eqb_eq in H; exact H.
  - intros H; apply Nat.eqb_eq; exact H.
Qed.

(* 5. The overlap report keeps every non-NONE overlap. *)
Lemma report_keeps_all_overlaps : forall (l : list bool),
  filter (fun none => report_on_overlap none) l = filter (fun none => negb none) l.
Proof.
  intros l; induction l as [| c tl IH]; simpl.
  - reflexivity.
  - destruct c; simpl; [rewrite IH; reflexivity | rewrite IH; reflexivity].
Qed.
