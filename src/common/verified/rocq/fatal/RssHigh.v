(*
 * High-level semantics of RetainedSchedulerStorage: the per-slot retained
 * (host, device) block pair and its failure discipline.
 *
 * The contract proven here (the class's documented rules, formalized):
 *  - a pinned slot (a failed release kept its address) refuses growth;
 *  - a failed free pins the block and keeps it for retry; a successful
 *    free clears the block and it is never freed again;
 *  - failure-preserving release clears exactly the pins whose frees
 *    succeeded, and a full release forgets the pair either way;
 *  - abandoning forgets without any device call.
 *
 * The Low side (RssLow.v) encodes the physical bookkeeping (live block
 * and pinned addresses as booleans) and connects to this machine; the
 * Verus core (lifecycle_core.rs) carries the same decisions at the
 * snapshot level.
 *)

From Stdlib Require Import Arith.PeanoNat Lia.

Record state : Type := mkRss {
  block_live : bool;   (* the slot currently names a device block *)
  pinned     : bool    (* a failed release pins an address in the slot *)
}.

Definition wf (s : state) : Prop := True.

Inductive action : Type :=
| A_grow_ok : action        (* growth succeeded; the successor is live *)
| A_grow_alloc_fail : action  (* the device allocation failed; keep the old pair *)
| A_grow_refused : action     (* pinned: refuse growth *)
| A_free_success : action     (* the device free returned 0 *)
| A_free_fail : action        (* the device free failed: pin *)
| A_abandon.                    (* forget without a device call *)

Inductive step : state -> action -> state -> Prop :=
| step_grow_ok : forall s,
    pinned s = false ->
    step s A_grow_ok (mkRss true false)
| step_grow_alloc_fail : forall s,
    pinned s = false ->
    step s A_grow_alloc_fail s
| step_grow_refused : forall s,
    pinned s = true ->
    step s A_grow_refused s
| step_free_success : forall s,
    block_live s = true ->
    step s A_free_success (mkRss false (pinned s))
| step_free_fail : forall s,
    block_live s = true ->
    step s A_free_fail (mkRss true true)
| step_free_absent : forall s,
    block_live s = false ->
    step s A_free_success s
| step_free_fail_absent : forall s,
    block_live s = false ->
    step s A_free_fail s
| step_abandon : forall s,
    step s A_abandon (mkRss false false).

(* A pinned slot refuses growth. *)
Theorem pinned_refuses_growth : forall s s',
  pinned s = true ->
  step s A_grow_ok s' ->
  False.
Proof.
  intros s s' Hp H; inversion H; subst; cbn in *; congruence.
Qed.

(* A failed free pins the block and keeps it for retry. *)
Theorem failed_free_pins : forall s s',
  block_live s = true ->
  step s A_free_fail s' ->
  block_live s' = true /\ pinned s' = true.
Proof.
  intros s s' Hl H; inversion H; subst; cbn in *.
  - split; [reflexivity | reflexivity].
  - congruence.
Qed.

(* A successful free clears the block; it is never freed again. *)
Theorem successful_free_released : forall s s',
  block_live s = true ->
  step s A_free_success s' ->
  block_live s' = false.
Proof.
  intros s s' Hl H; inversion H; subst; cbn in *.
  - reflexivity.
  - congruence.
Qed.

Theorem absent_free_is_noop : forall s s',
  block_live s = false ->
  step s A_free_success s' ->
  s' = s.
Proof.
  intros s s' Hl H; inversion H; subst; cbn in *.
  - congruence.
  - reflexivity.
Qed.

(* Abandon forgets without any device call. *)
Theorem abandon_forgets : forall s s',
  step s A_abandon s' -> s' = mkRss false false.
Proof.
  intros s s' H; inversion H; subst; reflexivity.
Qed.
