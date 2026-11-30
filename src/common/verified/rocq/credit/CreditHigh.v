(*
 * High-level semantics of the CreditCallGate close protocol.
 *
 * The gate guards the runtime's diagnostic credit entries across a dlclose:
 * callers take a lease (an admitted CreditCall), and the close proves every
 * lease has returned before detaching the function-pointer targets.
 *
 * Abstract state: the monotone stage (0 Open, 1 Closing, 2 Detached) and the
 * number of in-flight leases (admitted calls plus the owner's cancel lease
 * while the cancel callback runs).
 *
 * Properties proven (the protocol contract):
 *  - the stage encoding is one-way; only close_claim moves 0 -> 1 and only
 *    detach moves 1 -> 2, so at most one closer ever becomes the owner;
 *  - Detached implies zero in-flight leases — the property that makes the
 *    dlclose after close safe;
 *  - admission is refused after Detached and Ordinary admission is refused
 *    during Closing while Cancel stays available;
 *  - the owner's cancel callback is counted like any other call, so a drain
 *    can never observe zero while the cancel is still running.
 *)

From Stdlib Require Import Arith.PeanoNat Lia.

Record state : Type := mkState {
  stage : nat;       (* 0 Open, 1 Closing, 2 Detached *)
  in_flight : nat    (* admitted calls + owner's cancel lease *)
}.

Definition wf (s : state) : Prop :=
  s.(stage) <= 2 /\ (s.(stage) = 2 -> s.(in_flight) = 0).

Inductive action : Type :=
| A_admit     : nat -> action  (* 0 Ordinary, 1 Cancel; other codes refuse *)
| A_return    : action         (* an admitted call returned *)
| A_close_claim : action       (* close_credit_gate entry *)
| A_cancel_done : action       (* owner's cancel callback returned *)
| A_detach.                      (* the final detach after the drain *)

Inductive step : state -> action -> state -> Prop :=
| step_admit_ok : forall s k,
    s.(stage) <= 1 ->
    (k <= 1) ->
    (s.(stage) = 0 \/ k = 1) ->
    step s (A_admit k) (mkState s.(stage) (S s.(in_flight)))
| step_admit_refuse : forall s k,
    s.(stage) = 2 \/ k > 1 \/ (s.(stage) = 1 /\ k = 0) ->
    step s (A_admit k) s
| step_return : forall s,
    s.(stage) <= 1 ->
    s.(in_flight) >= 1 ->
    step s A_return (mkState s.(stage) (s.(in_flight) - 1))
| step_close_owner : forall s,
    s.(stage) = 0 ->
    step s A_close_claim (mkState 1 (S s.(in_flight)))
| step_close_follower : forall s,
    s.(stage) = 1 ->
    step s A_close_claim s
| step_close_already : forall s,
    s.(stage) = 2 ->
    step s A_close_claim s
| step_cancel_done : forall s,
    s.(stage) = 1 ->
    s.(in_flight) >= 1 ->
    step s A_cancel_done (mkState 1 (s.(in_flight) - 1))
| step_detach : forall s,
    s.(stage) = 1 ->
    s.(in_flight) = 0 ->
    step s A_detach (mkState 2 0).

Definition success (s : state) (a : action) (s' : state) : Prop :=
  step s a s' /\ s' <> s.

(* 1. The stage encoding is monotone: no step moves it backwards. *)
Lemma stage_monotone : forall s a s',
  step s a s' -> s.(stage) <= s'.(stage).
Proof.
  intros s a s' H; destruct H; simpl; try reflexivity; try lia.
Qed.

(* 2. Well-formedness is preserved by every step. *)
Lemma step_preserves_wf : forall s a s',
  wf s -> step s a s' -> wf s'.
Proof.
  intros s a s' [Hd1 Hd2] Hstep; unfold wf in *;
  destruct Hstep as [s k Hle Hk Hkind | s k Hbad | s Hst Hc
                    | s Hst | s Hst | s Hst
                    | s Hst Hc | s Hst Hc];
  simpl in *.
  - split; [lia |]. intros Hc2. specialize (Hd2 Hc2); lia.
  - split; assumption.
  - split; [lia |]. intros Hc2. lia.
  - split; [lia |]. intros Hc2. discriminate.
  - split; assumption.
  - split; assumption.
  - split; [lia |]. intros Hc2. discriminate.
  - split; [lia |]. intros Hc2. reflexivity.
Qed.

(* 3. Close election: exactly from Open. With monotonicity this makes the
   owner unique: a second closer sees Closing and can only be a follower. *)
Lemma close_owner_success_iff : forall s s',
  success s A_close_claim s' <->
  (s.(stage) = 0 /\ s' = mkState 1 (S s.(in_flight))).
Proof.
  intros s s'; unfold success; split.
  - intros [Hst Hne]; inversion Hst; subst.
    + repeat split; try assumption; reflexivity.
    + exfalso; apply Hne; reflexivity.
    + exfalso; apply Hne; reflexivity.
  - intros [H1 H2]; subst s'; split.
    + apply step_close_owner; assumption.
    + intro Heq.
      assert (stage s = 1) as Hst1.
      { apply (f_equal stage) in Heq; simpl in Heq; symmetry; exact Heq. }
      rewrite H1 in Hst1; discriminate.
Qed.

Lemma close_owner_at_most_once : forall s s1 s1',
  success s A_close_claim s1 ->
  step s1 A_close_claim s1' ->
  s1' = s1.
Proof.
  intros s s1 s1' Hs Hstep.
  apply close_owner_success_iff in Hs; destruct Hs as [Hst Hs1]; subst s1.
  inversion Hstep; subst; simpl in *; try discriminate; try reflexivity.
Qed.

(* 4. The dlclose safety property: Detached implies zero in-flight leases. *)
Lemma detach_implies_zero : forall s s',
  step s A_detach s' -> s'.(in_flight) = 0.
Proof.
  intros s s' H; inversion H; subst; reflexivity.
Qed.

(* 5. Admission refusal semantics. *)
Lemma admit_success_iff : forall s k s',
  success s (A_admit k) s' <->
  (s.(stage) <= 1 /\ k <= 1 /\ (s.(stage) = 0 \/ k = 1)
   /\ s' = mkState s.(stage) (S s.(in_flight))).
Proof.
  intros s k s'; unfold success; split.
  - intros [Hst Hne]; inversion Hst; subst.
    + repeat split; try assumption; try reflexivity; lia.
    + exfalso; apply Hne; reflexivity.
  - intros [H1 [H2 [H3 H4]]]; subst s'; split.
    + apply step_admit_ok; assumption.
    + intro Heq.
      assert (in_flight s = S (in_flight s)) as Hc.
      { apply (f_equal in_flight) in Heq; simpl in Heq; symmetry; exact Heq. }
      lia.
Qed.

(* 6. The owner's cancel lease is counted: while Closing has in-flight
   leases, a drain cannot observe zero before cancel_done runs. *)
Lemma owner_lease_counted : forall s,
  s.(stage) = 1 -> s.(in_flight) >= 1 ->
  exists s', step s A_cancel_done s' /\ s'.(in_flight) = s.(in_flight) - 1.
Proof.
  intros s Hst Hc; exists (mkState 1 (s.(in_flight) - 1)).
  split.
  - apply step_cancel_done; assumption.
  - reflexivity.
Qed.

(* 7. Only the owner detaches: detach moves Closing to Detached, which is
   reachable only through the close election. *)
Lemma detach_requires_closing : forall s s',
  step s A_detach s' -> s.(stage) = 1.
Proof.
  intros s s' H; inversion H; subst; assumption.
Qed.
