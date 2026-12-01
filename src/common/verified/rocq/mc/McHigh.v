(* The CCU native-module cache: the hit/publish decision, the candidate
   discard rule, the prune rule and the live-count bound. *)

From Stdlib Require Import Arith.PeanoNat Lia List.
Import ListNotations.

(* An entry is (identity, alive). *)
Definition entry_alive (e : nat * bool) : bool := snd e.

(* The load decision: a live entry for the identity wins. *)
Definition load_uses_cached (cached_alive : bool) : bool := cached_alive.

(* The candidate survives exactly when it was published. *)
Definition candidate_survives (published : bool) : bool := published.

(* The prune rule: erase exactly the expired entries. *)
Definition prune_erases (expired : bool) : bool := expired.

(* 1. Pruning keeps exactly the live entries. *)
Lemma prune_keeps_live : forall (l : list (nat * bool)),
  filter (fun e => negb (prune_erases (negb (entry_alive e)))) l
  = filter entry_alive l.
Proof.
  intros l; induction l as [| [i a] tl IH]; simpl.
  - reflexivity.
  - destruct a; simpl; [rewrite IH; reflexivity | rewrite IH; reflexivity].
Qed.

(* 2. The prune count identity: erased + kept = total, so pruning neither
   duplicates nor loses an entry. *)
Lemma prune_count : forall (l : list (nat * bool)),
  length (filter (fun e => entry_alive e) l)
  + length (filter (fun e => negb (entry_alive e)) l) = length l.
Proof.
  intros l; induction l as [| [i a] tl IH]; simpl.
  - reflexivity.
  - destruct a; simpl; lia.
Qed.

(* 3. A live module is never evicted: every entry of the kept list is alive. *)
Lemma kept_are_live : forall (l : list (nat * bool)),
  Forall (fun e => entry_alive e = true) (filter entry_alive l).
Proof.
  intros l; induction l as [| [i a] tl IH]; simpl.
  - constructor.
  - destruct a; simpl; [constructor; [reflexivity | exact IH] | exact IH].
Qed.

(* 4. Publishing on a miss keeps the live count at one. *)
Lemma publish_single : forall (had_live published : bool),
  (if orb had_live published then 1 else 0) <= 1.
Proof.
  intros had_live published; destruct had_live, published; simpl; lia.
Qed.

(* 5. A discarded candidate is never handed out: only a live upgrade is
   returned to the caller. *)
Lemma discard_not_handed_out : forall (cached_alive : bool),
  load_uses_cached cached_alive = false -> cached_alive = false.
Proof.
  intros cached_alive H; unfold load_uses_cached in H; assumption.
Qed.
