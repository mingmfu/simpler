(*
 * Low-level encoding of the fatal-shutdown latch: the two physical
 * booleans (fatal_started, completed) exactly as the C++ latch stores
 * them, the relational step mirroring the verified decisions, and the
 * correspondence into FatalHigh.v.
 *
 * Division of labor (identical in shape to the CreditCallGate and mailbox
 * cores): the physical exchange and store stay in the C++ header with
 * their original memory orderings; every decision is the verified
 * function of lifecycle_core.rs, and this module connects the protocol
 * contract to the encoding.
 *)

From Stdlib Require Import Arith.PeanoNat Lia.
From SimplerLifecycle Require Import FatalHigh.

Record state : Type := mkLow {
  l_fatal : bool;          (* fatal_started *)
  l_completed : bool       (* completed *)
}.

Definition wf (l : state) : Prop :=
  l.(l_completed) = true -> l.(l_fatal) = true.

Definition encode_state (l : state) : FatalHigh.state :=
  FatalHigh.mkState l.(l_fatal) l.(l_completed) l.(l_fatal).

Definition encode_action (a : action) : action := a.

Definition encode_result (l' : state) : FatalHigh.state := encode_state l'.

Inductive low_step : state -> action -> state -> Prop :=
| low_exchange_first : forall l,
    l.(l_fatal) = false ->
    low_step l A_exchange (mkLow true l.(l_completed))
| low_exchange_repeat : forall l,
    l.(l_fatal) = true ->
    low_step l A_exchange l
| low_complete_ok : forall l,
    l.(l_fatal) = true ->
    l.(l_completed) = false ->
    low_step l A_complete (mkLow l.(l_fatal) true)
| low_complete_refused : forall l,
    l.(l_fatal) = false ->
    low_step l A_complete l
| low_complete_twice : forall l,
    l.(l_completed) = true ->
    low_step l A_complete l
| low_rearm : forall l,
    low_step l A_rearm (mkLow false false).

(* Every Low transition is a High step on the encoded states. *)
Theorem low_step_correspondence : forall l a l',
  low_step l a l' ->
  wf l ->
  FatalHigh.step (encode_state l) (encode_action a) (encode_state l').
Proof.
  intros l a l' H Hwf; unfold encode_state, encode_action in *;
  inversion H; subst.
  - apply FatalHigh.step_exchange_first; cbn; assumption.
  - apply FatalHigh.step_exchange_repeat; cbn; assumption.
  - apply FatalHigh.step_complete_ok; cbn; [assumption | assumption].
  - apply FatalHigh.step_complete_refused; cbn; assumption.
  - apply FatalHigh.step_complete_twice; cbn; assumption.
  - apply FatalHigh.step_rearm.
Qed.

(* Well-formedness is preserved on the Low side. *)
Theorem low_step_preserves_wf : forall l a l',
  wf l -> low_step l a l' -> wf l'.
Proof.
  intros l a l' H Hstep; unfold wf in *;
  inversion Hstep; subst; cbn [l_fatal l_completed] in *.
  - intros Hc; reflexivity.
  - intros Hc; apply H; exact Hc.
  - intros Hc; exact H0.
  - intros Hc; apply H; exact Hc.
  - intros Hc; apply H; exact Hc.
  - intros Hc; discriminate.
Qed.

(* The publication order on the encoding: completed implies fatal. *)
Theorem low_completed_implies_fatal : forall l,
  wf l -> l.(l_completed) = true -> l.(l_fatal) = true.
Proof.
  intros l H Hc; apply H; exact Hc.
Qed.

(* The first-election is exactly-once on the encoding. *)
Theorem low_first_at_most_once : forall l l1 l1',
  low_step l A_exchange l1 ->
  l1 <> l ->
  low_step l1 A_exchange l1' ->
  l1' = l1.
Proof.
  intros l l1 l1' H1 Hne H2.
  inversion H1; subst.
  - inversion H2; subst; cbn in *; try reflexivity.
    all: exfalso; discriminate.
  - exfalso; apply Hne; reflexivity.
Qed.
