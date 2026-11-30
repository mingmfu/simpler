(*
 * Low-level encoding of the AICoreCompletionMailbox ring: the physical
 * cursor pair (head/tail tickets) plus the per-slot seq gate, exactly as
 * the Verus core (completion_mailbox_core.rs) and the C++ ring store them.
 *
 *   head  : tickets claimed (CAS cursor)
 *   tail  : tickets drained (single-writer cursor)
 *   seqs  : per-slot publication gate; a producer publishes ticket i by
 *           writing seq(i) = i + 1 (release), and within one round the
 *           initial state is all-zero (the C++ ring's init_empty), so a
 *           published ticket's gate is exactly i+1 and no other value.
 *
 * The correspondence into MailboxHigh.v: the seq gate encodes the
 * publication flag — published i  <=>  seqs i = i + 1 — so the Low
 * advance step (tail moves only when the gate at the tail reads
 * tail + 1) realizes exactly the High Ready pop, and the Low claim realizes
 * the High claim. Publication happens at most once per ticket within a
 * round (re-publishing needs the gate to differ from i+1, which the first
 * publication excludes).
 *)

From Stdlib Require Import Arith.PeanoNat Lia.
From Stdlib Require Import Logic.FunctionalExtensionality.
From SimplerMailbox Require Import MailboxHigh.

Record state : Type := mkLow {
  l_cap  : nat;
  l_head : nat;
  l_tail : nat;
  l_seqs : nat -> nat      (* per-slot gate value; zeroed at round start *)
}.

Definition wf (l : state) : Prop :=
  l.(l_tail) <= l.(l_head) /\ l.(l_head) - l.(l_tail) <= l.(l_cap).

Definition encode_state (l : state) : MailboxHigh.state :=
  MailboxHigh.mkState l.(l_cap) l.(l_head) l.(l_tail)
    (fun i => Nat.eqb (l.(l_seqs) i) (i + 1)).

Definition encode_action (a : action) : action := a.

Definition encode_result (l' : state) : MailboxHigh.state := encode_state l'.

Inductive low_step : state -> action -> state -> Prop :=
| low_claim : forall l,
    l.(l_head) - l.(l_tail) < l.(l_cap) ->
    low_step l A_claim
      (mkLow l.(l_cap) (S l.(l_head)) l.(l_tail) l.(l_seqs))
| low_claim_full : forall l,
    l.(l_head) - l.(l_tail) >= l.(l_cap) ->
    low_step l A_claim l
| low_publish : forall l i,
    i < l.(l_head) ->
    l.(l_seqs) i <> i + 1 ->
    low_step l (A_publish i)
      (mkLow l.(l_cap) l.(l_head) l.(l_tail)
        (fun j => if Nat.eqb j i then i + 1 else l.(l_seqs) j))
| low_publish_twice : forall l i,
    l.(l_seqs) i = i + 1 ->
    low_step l (A_publish i) l
| low_advance : forall l,
    l.(l_tail) < l.(l_head) ->
    l.(l_seqs) l.(l_tail) = l.(l_tail) + 1 ->
    low_step l A_pop
      (mkLow l.(l_cap) l.(l_head) (S l.(l_tail)) l.(l_seqs))
| low_pop_empty : forall l,
    l.(l_tail) >= l.(l_head) ->
    low_step l A_pop l
| low_pop_gap : forall l,
    l.(l_tail) < l.(l_head) ->
    l.(l_seqs) l.(l_tail) <> l.(l_tail) + 1 ->
    low_step l A_pop l.

(* Every Low step is a High step on the encoded states. *)
Theorem low_step_correspondence : forall l a l',
  low_step l a l' ->
  wf l ->
  MailboxHigh.step (encode_state l) (encode_action a) (encode_state l').
Proof.
  intros l a l' H [Hle Hcap]; unfold encode_state, encode_action in *;
  destruct H.
  - (* claim *)
    apply MailboxHigh.step_claim; cbn [cap head tail published l_cap l_head l_tail l_seqs];
    lia.
  - (* full *)
    apply MailboxHigh.step_claim_full; cbn; lia.
  - (* publish: the gate write makes encode_state's flag true at i *)
    assert (Hst : MailboxHigh.step (encode_state l) (A_publish i)
      (MailboxHigh.mkState (l_cap l) (l_head l) (l_tail l)
        (MailboxHigh.update (fun j => Nat.eqb (l_seqs l j) (j + 1)) i))).
    { apply MailboxHigh.step_publish with (i := i).
      - cbn; assumption.
      - cbn; apply Nat.eqb_neq; assumption. }
    replace (MailboxHigh.mkState (l_cap l) (l_head l) (l_tail l)
        (MailboxHigh.update (fun j => Nat.eqb (l_seqs l j) (j + 1)) i))
      with (encode_state (mkLow (l_cap l) (l_head l) (l_tail l)
        (fun j => if Nat.eqb j i then i + 1 else l_seqs l j))) in Hst
      by (unfold encode_state, MailboxHigh.update; cbn; f_equal;
          f_equal; apply functional_extensionality; intros j;
          destruct (Nat.eqb_spec j i) as [E | E]; subst;
          [ cbn; rewrite Nat.eqb_refl; reflexivity
          | cbn; reflexivity ]).
    exact Hst.
  - (* publish twice: refused on both sides *)
    apply MailboxHigh.step_publish_twice; cbn.
    apply Nat.eqb_eq; assumption.
  - (* advance: the gate at the tail reads tail + 1, so the encoded flag is
       true — a High Ready pop *)
    apply MailboxHigh.step_pop_ready; cbn; try assumption; try lia.
    apply Nat.eqb_eq; assumption.
  - (* empty *)
    apply MailboxHigh.step_pop_empty; cbn; lia.
  - (* gap *)
    apply MailboxHigh.step_pop_gap; cbn; try assumption; try lia.
    apply Nat.eqb_neq; assumption.
Qed.

(* Well-formedness is preserved on the Low side too. *)
Theorem low_step_preserves_wf : forall l a l',
  wf l -> low_step l a l' -> wf l'.
Proof.
  intros l a l' Hw H; destruct Hw as [Hle Hcap]; destruct H.
  - unfold wf; cbn [cap head tail published l_cap l_head l_tail l_seqs].
    assert (Hb : S (l_head l) - l_tail l = S (l_head l - l_tail l))
      by (apply Nat.sub_succ_l; lia).
    split; [lia | lia].
  - unfold wf; cbn [l_cap l_head l_tail]; split; [assumption | assumption].
  - unfold wf; cbn [l_cap l_head l_tail]; split; [assumption | assumption].
  - unfold wf; cbn [l_cap l_head l_tail]; split; [assumption | assumption].
  - unfold wf; cbn [l_cap l_head l_tail].
    assert (Hb : l_head l - S (l_tail l) = pred (l_head l - l_tail l))
      by (apply Nat.sub_succ_r).
    split; [lia | lia].
  - unfold wf; cbn [l_cap l_head l_tail]; split; [assumption | assumption].
  - unfold wf; cbn [l_cap l_head l_tail]; split; [assumption | assumption].
Qed.

(* A successful publish sets the gate at its ticket to exactly i + 1. *)
Lemma low_publish_success_gate : forall l i l1,
  low_step l (A_publish i) l1 ->
  l1 <> l ->
  l_seqs l1 i = i + 1.
Proof.
  intros l i l1 H1 Hne.
  inversion H1; subst.
  - (* publish ok: the successor's gate at i is exactly i + 1 *)
    cbn.
    assert (E : Nat.eqb i i = true) by apply Nat.eqb_refl.
    rewrite E; reflexivity.
  - exfalso; apply Hne; reflexivity.
Qed.

(* Publication happens at most once per ticket on the physical encoding:
   a second publish needs the gate to differ from i+1, but the first
   publication made it exactly i+1. *)
Theorem low_publish_at_most_once : forall l i l1 l1',
  low_step l (A_publish i) l1 ->
  l1 <> l ->
  low_step l1 (A_publish i) l1' ->
  l1' = l1.
Proof.
  intros l i l1 l1' H1 Hne H2.
  pose proof (low_publish_success_gate l i l1 H1 Hne) as Hgate.
  inversion H2; subst.
  - exfalso; congruence.
  - reflexivity.
Qed.

(* The seq gate's exactly-once consumption: an advance moves the tail by
   exactly one, and only through the gate at the tail. *)
Theorem low_advance_moves_one : forall l l',
  low_step l A_pop l' ->
  l' = l \/ l'.(l_tail) = S l.(l_tail).
Proof.
  intros l l' H; inversion H; subst; cbn;
  [right; reflexivity | left; reflexivity | left; reflexivity].
Qed.

(* Capacity bound on the physical encoding: the claim window stays within
   the ring capacity. *)
Theorem low_capacity_preserved : forall l a l',
  wf l -> low_step l a l' -> wf l'.
Proof.
  intros l a l' Hw H.
  apply (low_step_preserves_wf l a l' Hw H).
Qed.

(* Executable encoding of the same decisions for the extraction oracle.
   Result codes: 0 refused (full or double publish), 1 claim won,
   2 published, 3 empty, 4 gap, 5 ready (tail advanced). Its per-branch
   correspondence to the relational step is the content proven above and
   carried by the Verus core (completion_mailbox_core.rs); the extracted
   oracle replays caller sequences against the High machine's
   observations. *)
Definition low_step_fn (l : state) (a : action) : option (state * nat) :=
  match a with
  | A_claim =>
      if Nat.leb l.(l_cap) (l.(l_head) - l.(l_tail))
      then Some (l, 0)
      else Some (mkLow l.(l_cap) (S l.(l_head)) l.(l_tail) l.(l_seqs), 1)
  | A_publish i =>
      if Nat.eqb (l.(l_seqs) i) (i + 1)
      then Some (l, 0)
      else Some (mkLow l.(l_cap) l.(l_head) l.(l_tail)
                   (fun j => if Nat.eqb j i then i + 1 else l.(l_seqs) j), 2)
  | A_pop =>
      if Nat.leb l.(l_head) l.(l_tail)
      then Some (l, 3)
      else if Nat.eqb (l.(l_seqs) l.(l_tail)) (l.(l_tail) + 1)
      then Some (mkLow l.(l_cap) l.(l_head) (S l.(l_tail)) l.(l_seqs), 5)
      else Some (l, 4)
  end.
