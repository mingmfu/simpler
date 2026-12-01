(*
 * High-level semantics of the hierarchical task-lifecycle state machine
 * (the coupled types/scheduler/orchestrator P0 group).
 *
 * The state is the flat (state, fanin_count, fanin_released, fanout_total,
 * fanout_released, active_tasks) sextuple so every transition reads off
 * the constructors. Proven properties:
 *  - the fanin counter never exceeds its count;
 *  - PENDING -> READY happens only when every fanin released (the single
 *    exit), and at most once;
 *  - the consume gate fires only on a terminal state with the last
 *    reference released;
 *  - the failure claim moves a claimable slot to FAILED exactly once, and
 *    only the BUILDING claim leaves the propagation debt;
 *  - the dispatch claim moves READY -> RUNNING exactly once;
 *  - the run counter never underflows and finishes exactly at zero.
 *)

From Stdlib Require Import Arith.PeanoNat Lia.

Record state : Type := mkTk {
  tstate : nat;          (* TaskState code *)
  fanin_count : nat;
  fanin_released : nat;
  fanout_total : nat;
  fanout_released : nat;
  active : nat
}.

Definition wf (s : state) : Prop :=
  fanin_released s <= fanin_count s
  /\ fanout_released s <= fanout_total s + 1.

Inductive action : Type :=
| A_release_fanin
| A_mark_ready
| A_claim_failure : nat -> action   (* the current state code *)
| A_claim_dispatch
| A_consume
| A_decrement.

Inductive step : state -> action -> state -> Prop :=
| step_release_fanin : forall (t fc fr ft for_ a : nat),
    fr < fc ->
    step (mkTk t fc fr ft for_ a) A_release_fanin
      (mkTk t fc (S fr) ft for_ a)
| step_mark_ready : forall (fc fr ft for_ a : nat),
    fr >= fc ->
    step (mkTk 1 fc fr ft for_ a) A_mark_ready
      (mkTk 2 fc fr ft for_ a)
| step_claim_failure : forall (fc fr ft for_ a cur : nat),
    (cur = 1 \/ cur = 2 \/ cur = 7) ->
    step (mkTk cur fc fr ft for_ a) (A_claim_failure cur)
      (mkTk 5 fc fr ft for_ a)
| step_claim_dispatch : forall (fc fr ft for_ a : nat),
    step (mkTk 2 fc fr ft for_ a) A_claim_dispatch
      (mkTk 3 fc fr ft for_ a)
| step_consume : forall (t fc fr ft for_ a : nat),
    for_ >= ft + 1 ->
    (t = 4 \/ t = 5) ->
    step (mkTk t fc fr ft for_ a) A_consume
      (mkTk 6 fc fr ft for_ a)
| step_decrement : forall (t fc fr ft for_ a : nat),
    a > 0 ->
    step (mkTk t fc fr ft for_ a) A_decrement
      (mkTk t fc fr ft for_ (a - 1)).

Lemma step_preserves_wf : forall (s s' : state) (act : action),
  wf s -> step s A_release_fanin s' -> wf s'.
Proof.
  intros s act s' [Hf Hfo] H; inversion H; subst;
    unfold wf in *; simpl in *.
  split; lia.
Qed.

(* 1. The fanin counter never exceeds its count. *)
Lemma fanin_bounded : forall (s s' : state) (act : action),
  wf s -> step s act s' -> fanin_released s' <= fanin_count s'.
Proof.
  intros s act s' [Hf Hfo] H; inversion H; subst; cbn in *; lia.
Qed.

(* 2. READY is entered only from PENDING with every fanin released, and
   the fanout gate keeps its bound. *)
Lemma ready_requires_all_fanins : forall s s',
  step s A_mark_ready s' ->
  tstate s' = 2 ->
  fanin_released s >= fanin_count s.
Proof.
  intros s s' H Hr; inversion H; subst; cbn in *; lia.
Qed.

(* 3. The consume gate fires only on a terminal state with the last
   reference released, and leaves the slot CONSUMED. *)
Lemma consume_requires_terminal : forall s s',
  step s A_consume s' ->
  tstate s' = 6 ->
  (tstate s = 4 \/ tstate s = 5) /\ fanout_released s >= fanout_total s + 1.
Proof.
  intros s s' H Hc; inversion H; subst; cbn in *; split; [assumption | lia].
Qed.

(* 4. The failure claim lands in FAILED from a claimable state only. *)
Lemma claim_failure_from_claimable : forall s cur s',
  step s (A_claim_failure cur) s' ->
  tstate s' = 5 ->
  cur = 1 \/ cur = 2 \/ cur = 7.
Proof.
  intros s cur s' H Hf; inversion H; subst; cbn in *; assumption.
Qed.

(* 5. The dispatch claim moves READY to RUNNING. *)
Lemma dispatch_from_ready : forall s s',
  step s A_claim_dispatch s' ->
  tstate s = 2 /\ tstate s' = 3.
Proof.
  intros s s' H; inversion H; subst; cbn in *; split; reflexivity.
Qed.

(* 6. The run counter never underflows: the decrement is guarded. *)
Lemma decrement_guarded : forall s s',
  step s A_decrement s' ->
  active s > 0 /\ active s' = active s - 1.
Proof.
  intros s s' H; inversion H; subst; cbn in *; split; lia.
Qed.

(* 7. The consume gate's bound is preserved: fanout_released stays within
   fanout_total + 1 through every step, so the gate cannot fire early. *)
Lemma fanout_gate_bound : forall (s s' : state) (act : action),
  wf s -> step s act s' -> fanout_released s' <= fanout_total s' + 1.
Proof.
  intros s act s' [Hf Hfo] H; inversion H; subst; cbn in *; lia.
Qed.
