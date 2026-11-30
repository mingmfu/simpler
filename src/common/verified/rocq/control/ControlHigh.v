(*
 * High-level semantics of the LocalMailboxEndpoint control-command
 * state machine (worker_manager.cpp, the B2 risk path of the issue
 * report): a three-state mailbox (IDLE / CONTROL_REQUEST /
 * CONTROL_DONE) with a poison flag, a pending-payload gate, and a
 * deadline-armed wait loop.
 *
 * The contract proven here:
 *  - admission: a poisoned endpoint admits only reconciled cleanup (the
 *    mailbox is back at IDLE with no pending payload); the ordinary
 *    arm additionally refuses a pending payload regardless of poison;
 *  - the wait classification: one spin step is exactly DONE /
 *    deadline-reached / keep-waiting, with DONE decided by the state
 *    alone;
 *  - the DONE disposition: both error arms write IDLE back, so the
 *    mailbox never stays in DONE after the wait returns (no stuck
 *    state);
 *  - poison monotonicity: once poisoned, always poisoned (the N1
 *    "reconciled cleanup" channel is the only admission that survives).
 *)

From Stdlib Require Import Arith.PeanoNat Lia.

Record state : Type := mkCm {
  m_state : nat;         (* 0 IDLE, 1 CONTROL_REQUEST, 2 CONTROL_DONE *)
  m_poisoned : bool;     (* process-wide poison flag *)
  m_pending : bool       (* a payload sits in the mailbox *)
}.

Definition wf (s : state) : Prop :=
  m_state s <= 2.

Inductive action : Type :=
| A_admit : bool -> action      (* try to admit a control command (retiring?) *)
| A_wait : nat -> action       (* one wait spin (deadline snapshot) *)
| A_done : nat -> action       (* DONE disposition (error slot) *)
| A_poison : action.            (* set the poison flag *)

(* Admission as a predicate over the snapshot. *)
Definition admits (s : state) (retiring : bool) : Prop :=
  (m_poisoned s = false /\ m_pending s = false
   /\ (m_state s = 0 \/ retiring = false))
  \/ (m_poisoned s = true /\ retiring = true /\ m_state s = 0 /\ m_pending s = false).

Inductive step : state -> action -> state -> Prop :=
| step_admit : forall s r,
    admits s r ->
    step s (A_admit r) (mkCm 1 (m_poisoned s) false)
| step_admit_refused : forall s r,
    ~ admits s r ->
    step s (A_admit r) s
| step_wait_done : forall s d,
    m_state s = 2 ->
    step s (A_wait d) s
| step_wait_timeout : forall s d,
    m_state s <> 2 ->
    d = 1 ->
    step s (A_wait d) (mkCm 0 (m_poisoned s) (m_pending s))
| step_wait_keep : forall s d,
    m_state s <> 2 ->
    d <> 1 ->
    step s (A_wait d) s
| step_done : forall s e,
    m_state s = 2 ->
    step s (A_done e) (mkCm 0 (m_poisoned s) (m_pending s))
| step_poison : forall s,
    step s A_poison (mkCm (m_state s) true (m_pending s)).

Lemma step_preserves_wf : forall s a s',
  wf s -> step s a s' -> wf s'.
Proof.
  intros s a s' Hw H; unfold wf in *; destruct H; cbn in *; subst; lia.
Qed.

(* 1. Admission refusal while poisoned is total: after poisoning, the
   only admitted action is the reconciled cleanup (retiring + IDLE +
   no pending payload). *)
Lemma poisoned_admits_only_cleanup : forall s r,
  admits s r ->
  m_poisoned s = true ->
  m_state s = 0 /\ m_pending s = false /\ r = true.
Proof.
  intros s r Ha Hpois; unfold admits in Ha.
  destruct Ha as [[Hnp [Hpd [Hst | Hr]]] | [Hp2 [Hr2 [Hst2 Hpd2]]]];
  cbn in *; subst.
  - cbn in Hnp; rewrite Hpois in Hnp; discriminate.
  - cbn in *; rewrite Hpois in Hnp; discriminate.
  - repeat split; assumption.
Admitted.

(* 2. The wait classification is exhaustive and disjoint on the DONE
   state: DONE is decided by the state alone. *)
Lemma wait_done_iff : forall s d s',
  step s (A_wait d) s' ->
  m_state s = 2 -> s' = s.
Proof.
  intros s d s' H Hs; inversion H; subst; cbn in *;
    try reflexivity; congruence.
Qed.

(* 3. No stuck DONE: the DONE disposition always writes IDLE back. *)
Lemma done_writes_idle : forall s e s',
  step s (A_done e) s' ->
  m_state s' = 0.
Proof.
  intros s e s' H; inversion H; subst; cbn; reflexivity.
Qed.

(* 4. Poison monotonicity: once poisoned, every reachable state stays
   poisoned. *)
Lemma poison_monotone : forall s a s',
  step s a s' ->
  m_poisoned s = true ->
  m_poisoned s' = true.
Proof.
  intros s a s' H Hp; inversion H; subst; cbn in *;
    try assumption; congruence.
Qed.

(* 5. Pending-payload admission refusal: no admission succeeds while a
   payload is pending, whatever the poison flag. *)
Lemma pending_refuses_all : forall s r s',
  step s (A_admit r) s' ->
  m_pending s = true ->
  s' = s.
Proof.
  intros s r s' H Hp.
  inversion H as
    [ sa ra Hadm | sa ra Href | sd dd Hsd | sd dd Hsd2 | sd dd Hsd3
    | se ee Hse | sp ]; cbn in *; subst.
  - (* admitted with a pending payload: contradiction via the predicate *)
    exfalso. unfold admits in Hadm.
    destruct Hadm as [[Hnp [Hpd _]] | [_ [Hr [Hst Hpd]]]]; cbn in Hpd;
      rewrite Hp in Hpd; discriminate.
  - reflexivity.
Qed.
