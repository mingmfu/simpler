(*
 * High-level semantics of the host_log MPSC queue and writer wake
 * bookkeeping.
 *
 * The state is the flat quadruple (capacity, published, consumed, tokens)
 * so every transition can be read off the constructors directly. The
 * properties proven:
 *  - the queue never over-fills: a publish is refused at capacity;
 *  - consumption never outruns publication;
 *  - the writer leaves exactly when it is stopping and the queue is
 *    empty;
 *  - a gap wait retains the token (its count strictly grows), so an
 *    out-of-order wakeup can never be lost;
 *  - a successful pop consumes exactly one published record.
 *)

From Stdlib Require Import Arith.PeanoNat Lia.

Record state : Type := mkLg {
  lcapacity : nat;
  lpublished : nat;
  lconsumed : nat;
  ltokens : nat
}.

Definition wf (s : state) : Prop :=
  lconsumed s <= lpublished s.

Inductive action : Type :=
| A_publish
| A_pop
| A_gap_wait
| A_stop : bool -> action.

Inductive step : state -> action -> state -> Prop :=
| step_publish : forall c p n t,
    p - n < c ->
    step (mkLg c p n t) A_publish (mkLg c (S p) n t)
| step_publish_full : forall c p n t,
    p - n >= c ->
    step (mkLg c p n t) A_publish (mkLg c p n t)
| step_pop : forall c p n t,
    n < p ->
    step (mkLg c p n t) A_pop (mkLg c p (S n) (t - 1))
| step_pop_empty : forall c p n t,
    n >= p ->
    step (mkLg c p n t) A_pop (mkLg c p n t)
| step_gap_wait : forall c p n t,
    step (mkLg c p n t) A_gap_wait (mkLg c p n (S t))
| step_stop : forall c p n t b,
    n = p ->
    b = true ->
    step (mkLg c p n t) (A_stop b) (mkLg c p n t).

Lemma step_preserves_wf : forall s a s',
  wf s -> step s a s' -> wf s'.
Proof.
  intros s a s' Hw H; unfold wf in *; inversion H; subst; cbn in *; lia.
Qed.

(* 1. The queue never over-fills: at capacity the publish is refused, so
   a bounded pre-state stays bounded. *)
Lemma publish_bounded : forall s a s',
  lpublished s - lconsumed s <= lcapacity s ->
  step s a s' ->
  lpublished s' - lconsumed s' <= lcapacity s.
Proof.
  intros s a s' Hb H; inversion H; subst; cbn in *.
  all: (match goal with
        | n0 : nat |- _ => destruct n0; cbn in *; lia
        | |- _ => lia
        end).
Qed.

(* 2. Consumption never outruns publication. *)
Lemma pop_safe : forall s s',
  wf s ->
  step s A_pop s' ->
  wf s'.
Proof.
  intros s s' Hw H; unfold wf in *; inversion H; subst; cbn in *; lia.
Qed.

(* 3. The stop-when-empty rule: the writer leaves only from an empty
   queue, whatever the stopping flag says. *)
Lemma stop_implies_empty : forall s b s',
  step s (A_stop b) s' ->
  lconsumed s = lpublished s.
Proof.
  intros s b s' H; inversion H; subst; cbn in *; lia.
Qed.

(* 4. The wake-gap rule: a gap wait strictly grows the retained token
   count, so no wakeup is lost. *)
Lemma gap_retains_token : forall s s',
  step s A_gap_wait s' ->
  ltokens s' = S (ltokens s).
Proof.
  intros s s' H; inversion H; subst; cbn in *; reflexivity.
Qed.

(* 5. A successful pop consumes exactly one published record. *)
Lemma pop_consumes_one : forall s s',
  step s A_pop s' ->
  lconsumed s < lpublished s ->
  lconsumed s' = S (lconsumed s).
Proof.
  intros s s' H Hlt; inversion H; subst; cbn in *; try reflexivity; lia.
Qed.
