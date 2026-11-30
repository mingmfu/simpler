(*
 * Low-level encoding of RetainedSchedulerStorage's bookkeeping: the live
 * block flag and the pinned flag exactly as the C++ class stores them
 * (a non-null device_allocation_ means a live block; a non-null
 * failed_release_ means a pin), connected to RssHigh.v. The Verus core
 * (lifecycle_core.rs) carries the same decisions at the snapshot level.
 *)

From Stdlib Require Import Arith.PeanoNat Lia.
From SimplerLifecycle Require Import RssHigh.

Record state : Type := mkRssLow {
  r_live : bool;   (* device_allocation_ != null *)
  r_pin  : bool    (* failed_release_ != null *)
}.

Definition wf (l : state) : Prop := True.

Definition encode_state (l : state) : RssHigh.state :=
  RssHigh.mkRss l.(r_live) l.(r_pin).

Definition encode_action (a : action) : action := a.

Definition encode_result (l' : state) : RssHigh.state := encode_state l'.

Inductive low_step : state -> action -> state -> Prop :=
| low_grow_ok : forall l,
    l.(r_pin) = false ->
    low_step l A_grow_ok (mkRssLow true false)
| low_grow_alloc_fail : forall l,
    l.(r_pin) = false ->
    low_step l A_grow_alloc_fail l
| low_grow_refused : forall l,
    l.(r_pin) = true ->
    low_step l A_grow_refused l
| low_free_success : forall l,
    l.(r_live) = true ->
    low_step l A_free_success (mkRssLow false l.(r_pin))
| low_free_fail : forall l,
    l.(r_live) = true ->
    low_step l A_free_fail (mkRssLow true true)
| low_free_absent : forall l,
    l.(r_live) = false ->
    low_step l A_free_success l
| low_free_fail_absent : forall l,
    l.(r_live) = false ->
    low_step l A_free_fail l
| low_abandon : forall l,
    low_step l A_abandon (mkRssLow false false).

(* Every Low transition is a High step on the encoded states. *)
Theorem low_step_correspondence : forall l a l',
  low_step l a l' ->
  RssHigh.step (encode_state l) (encode_action a) (encode_state l').
Proof.
  intros l a l' H; unfold encode_state, encode_action in *;
  inversion H; subst.
  - apply RssHigh.step_grow_ok; cbn; assumption.
  - apply RssHigh.step_grow_alloc_fail; cbn; assumption.
  - apply RssHigh.step_grow_refused; cbn; assumption.
  - apply RssHigh.step_free_success; cbn; assumption.
  - apply RssHigh.step_free_fail; cbn; assumption.
  - apply RssHigh.step_free_absent; cbn; assumption.
  - apply RssHigh.step_free_fail_absent; cbn; assumption.
  - apply RssHigh.step_abandon.
Qed.

(* The pinned-refusal contract on the encoding. *)
Theorem low_pinned_refuses_growth : forall l l',
  l.(r_pin) = true ->
  low_step l A_grow_ok l' ->
  False.
Proof.
  intros l l' Hp H; inversion H; subst; cbn in *; congruence.
Qed.

(* A failed free pins and keeps the block on the encoding. *)
Theorem low_failed_free_pins : forall l l',
  l.(r_live) = true ->
  low_step l A_free_fail l' ->
  l'.(r_live) = true /\ l'.(r_pin) = true.
Proof.
  intros l l' Hl H; inversion H; subst; cbn in *.
  - split; reflexivity.
  - congruence.
Qed.

(* A successful free clears the live block on the encoding. *)
Theorem low_successful_free_releases : forall l l',
  l.(r_live) = true ->
  low_step l A_free_success l' ->
  l'.(r_live) = false.
Proof.
  intros l l' Hl H; inversion H; subst; cbn in *.
  - reflexivity.
  - congruence.
Qed.
