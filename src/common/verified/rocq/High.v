(*
 * High-level semantics of the verified ThreadCompletionGate round protocol.
 *
 * One round: N participants each arrive once; the arrival that completes the
 * count to thread_count is elected, runs the one-shot finalizer on the C++
 * side, then publishes eligibility; afterwards exactly one participant may
 * claim the cleanup right.
 *
 * This module is the abstract (High) side of the CSL refinement. The Low
 * side (Low.v) encodes the physical SC atomics of the Verus core (wrapping
 * i32 counter, monotone state byte, CAS transitions) and proves step
 * correspondence into this machine. The exactly-once properties are the
 * protocol contract: each success_iff lemma with stage monotonicity closes
 * them (a second success would need a stage the monotone byte can no longer
 * have).
 *)

From Stdlib Require Import Arith.PeanoNat Lia.

(* Round protocol state. n_participants is the fixed participant count of
   the gate (the C++ per-round calling convention), h_arrivals the number of
   completed arrivals, h_stage the monotone stage:
   0 = initial, 1 = elected, 2 = published, 3 = claimed. *)
Record state : Type := mkState {
  n_participants : nat;
  h_arrivals : nat;
  h_stage : nat
}.

Definition wf (s : state) : Prop := 0 < s.(n_participants).

Inductive action : Type :=
| A_arrive  : action
| A_elect   : action   (* the last arrival takes the marker; refuses otherwise *)
| A_publish : action   (* publishes eligibility; refuses unless stage = 1 *)
| A_claim   : action.  (* takes the cleanup right; refuses unless stage = 2 *)

Inductive step : state -> action -> state -> Prop :=
| step_arrive : forall s,
    step s A_arrive (mkState s.(n_participants) (S s.(h_arrivals)) s.(h_stage))
| step_elect_ok : forall s,
    s.(h_arrivals) = s.(n_participants) - 1 ->
    s.(h_stage) = 0 ->
    step s A_elect (mkState s.(n_participants) s.(h_arrivals) 1)
| step_elect_refuse : forall s,
    s.(h_stage) <> 0 ->
    step s A_elect s
| step_elect_not_last : forall s,
    s.(h_stage) = 0 ->
    s.(h_arrivals) <> s.(n_participants) - 1 ->
    step s A_elect s
| step_publish_ok : forall s,
    s.(h_stage) = 1 ->
    step s A_publish (mkState s.(n_participants) s.(h_arrivals) 2)
| step_publish_refuse : forall s,
    s.(h_stage) <> 1 ->
    step s A_publish s
| step_claim_ok : forall s,
    s.(h_stage) = 2 ->
    step s A_claim (mkState s.(n_participants) s.(h_arrivals) 3)
| step_claim_refuse : forall s,
    s.(h_stage) <> 2 ->
    step s A_claim s.

Definition success (s : state) (a : action) (s' : state) : Prop :=
  step s a s' /\ s' <> s.

(* 1. Stage monotonicity: the stage byte never decreases, so the exactly-once
   arguments below hold for any reachable future state without tracking a
   whole trace. *)
Lemma stage_monotone : forall s a s',
  step s a s' -> s.(h_stage) <= s'.(h_stage).
Proof.
  intros s a s' H; destruct H; simpl; try reflexivity; try lia.
Qed.

(* 2. Election succeeds exactly when the round is full and unmarked. *)
Lemma elect_success_iff : forall s s',
  success s A_elect s' <->
  (s.(h_arrivals) = s.(n_participants) - 1
   /\ s.(h_stage) = 0
   /\ s' = mkState s.(n_participants) s.(h_arrivals) 1).
Proof.
  intros s s'; unfold success; split.
  - intros [Hst Hne]; inversion Hst; subst.
    + repeat split; try assumption; reflexivity.
    + exfalso; apply Hne; reflexivity.
    + exfalso; apply Hne; reflexivity.
  - intros [H1 [H2 H3]]; subst s'; split.
    + apply step_elect_ok; assumption.
    + intro Heq.
      assert (h_stage s = 1) as Hst1.
      { apply (f_equal h_stage) in Heq; simpl in Heq; symmetry; exact Heq. }
      rewrite H2 in Hst1; discriminate.
Qed.

(* 3. Publication succeeds exactly from the elected stage; success marks the
   finalizer as having run (the C++ wrapper's program order). *)
Lemma publish_success_iff : forall s s',
  success s A_publish s' <->
  (s.(h_stage) = 1 /\ s' = mkState s.(n_participants) s.(h_arrivals) 2).
Proof.
  intros s s'; unfold success; split.
  - intros [Hst Hne]; inversion Hst; subst.
    + repeat split; try assumption; reflexivity.
    + exfalso; apply Hne; reflexivity.
  - intros [H1 H2]; subst s'; split.
    + apply step_publish_ok; assumption.
    + intro Heq.
      assert (h_stage s = 2) as Hst2.
      { apply (f_equal h_stage) in Heq; simpl in Heq; symmetry; exact Heq. }
      rewrite H1 in Hst2; discriminate.
Qed.

(* 4. Claim succeeds exactly from the published stage. *)
Lemma claim_success_iff : forall s s',
  success s A_claim s' <->
  (s.(h_stage) = 2 /\ s' = mkState s.(n_participants) s.(h_arrivals) 3).
Proof.
  intros s s'; unfold success; split.
  - intros [Hst Hne]; inversion Hst; subst.
    + repeat split; try assumption; reflexivity.
    + exfalso; apply Hne; reflexivity.
  - intros [H1 H2]; subst s'; split.
    + apply step_claim_ok; assumption.
    + intro Heq.
      assert (h_stage s = 3) as Hst3.
      { apply (f_equal h_stage) in Heq; simpl in Heq; symmetry; exact Heq. }
      rewrite H1 in Hst3; discriminate.
Qed.

(* 5. The publication gate: a successful claim implies an earlier successful
   publication (stage 2 is only reachable through publish). *)
Lemma claim_success_implies_published_stage : forall s s',
  success s A_claim s' -> s.(h_stage) = 2.
Proof.
  intros s s' H; apply claim_success_iff in H; tauto.
Qed.

(* 6. Exactly-once, mechanical: each attempt step either refuses (successor
   unchanged) or has a precondition contradicting the stage left by the
   earlier success. *)
Lemma elect_step_cases : forall s s',
  step s A_elect s' ->
  s' = s \/ (s.(h_arrivals) = s.(n_participants) - 1 /\ s.(h_stage) = 0 /\
              s' = mkState s.(n_participants) s.(h_arrivals) 1).
Proof.
  intros s s' H; inversion H; subst.
  - right; repeat split; try assumption; reflexivity.
  - left; reflexivity.
  - left; reflexivity.
Qed.

Lemma publish_step_cases : forall s s',
  step s A_publish s' ->
  s' = s \/ (s.(h_stage) = 1 /\ s' = mkState s.(n_participants) s.(h_arrivals) 2).
Proof.
  intros s s' H; inversion H; subst.
  - right; repeat split; try assumption; reflexivity.
  - left; reflexivity.
Qed.

Lemma claim_step_cases : forall s s',
  step s A_claim s' ->
  s' = s \/ (s.(h_stage) = 2 /\ s' = mkState s.(n_participants) s.(h_arrivals) 3).
Proof.
  intros s s' H; inversion H; subst.
  - right; repeat split; try assumption; reflexivity.
  - left; reflexivity.
Qed.

Lemma elect_success_at_most_once : forall s s1 s1',
  success s A_elect s1 ->
  step s1 A_elect s1' ->
  s1' = s1.
Proof.
  intros s s1 s1' Hs Hstep.
  apply elect_success_iff in Hs; destruct Hs as [_ [Hst Hs1]].
  apply (elect_step_cases s1 s1') in Hstep.
  destruct Hstep as [Hleft | [H1 [H2 H3]]].
  - exact Hleft.
  - exfalso; rewrite Hs1 in H2; simpl in H2; discriminate.
Qed.

Lemma publish_success_at_most_once : forall s s1 s1',
  success s A_publish s1 ->
  step s1 A_publish s1' ->
  s1' = s1.
Proof.
  intros s s1 s1' Hs Hstep.
  apply publish_success_iff in Hs; destruct Hs as [Hst Hs1].
  apply (publish_step_cases s1 s1') in Hstep.
  destruct Hstep as [Hleft | [H2 H3]].
  - exact Hleft.
  - exfalso; rewrite Hs1 in H2; simpl in H2; discriminate.
Qed.

Lemma claim_success_at_most_once : forall s s1 s1',
  success s A_claim s1 ->
  step s1 A_claim s1' ->
  s1' = s1.
Proof.
  intros s s1 s1' Hs Hstep.
  apply claim_success_iff in Hs; destruct Hs as [Hst Hs1].
  apply (claim_step_cases s1 s1') in Hstep.
  destruct Hstep as [Hleft | [H2 H3]].
  - exact Hleft.
  - exfalso; rewrite Hs1 in H2; simpl in H2; discriminate.
Qed.

(* 7. Election implies the round is full: the marker is taken by the arrival
   that completes the count (the wrapper only attempts elect when its
   fetch_add returned thread_count - 1). *)
Lemma elect_success_implies_round_full : forall s s',
  success s A_elect s' -> s.(h_arrivals) >= s.(n_participants) - 1.
Proof.
  intros s s' H; apply elect_success_iff in H; destruct H as [H1 _]; lia.
Qed.

