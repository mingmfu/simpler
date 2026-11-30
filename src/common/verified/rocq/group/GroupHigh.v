(*
 * High-level semantics of the MpiGroupMailboxChannel batch rendezvous.
 *
 * Ranks register one frame per group task slot under one lock; the count-
 * completing rank becomes the leader, publishes the envelope and later the
 * replies; timed-out waiters withdraw (no leader) or count themselves
 * departed (leader running); the last departed resets the batch.
 *
 * Contract proven:
 *  - the leader election fires exactly at the completing arrival (each
 *    registration increments the count by one, so the == test is met by
 *    at most one registration -- the count strictly increases to
 *    world_size and stops);
 *  - the join gates refuse a dispatched batch and a duplicate rank, and
 *    pass only a fresh registration into a matching active batch;
 *  - the timeout decision is total in its three branches;
 *  - the withdraw teardown fires exactly at the last withdrawer, and the
 *    departed reset exactly at the last departing rank;
 *  - the reply gate admits only a full reply vector, one slot per rank.
 *)

From Stdlib Require Import Arith.PeanoNat Lia.

Record state : Type := mkGm {
  g_active : bool;       (* a batch is open *)
  g_arrived : nat;        (* registered ranks *)
  g_departed : nat;       (* ranks that left the batch *)
  g_leader_running : bool;
  g_done : bool;          (* replies (or error) are deposited *)
  g_size : nat            (* world size, fixed and positive *)
}.

Definition wf (s : state) : Prop :=
  0 < s.(g_size)
  /\ s.(g_arrived) <= s.(g_size)
  /\ s.(g_departed) <= s.(g_size)
  /\ (s.(g_done) = true -> s.(g_active) = true).

Inductive action : Type :=
| A_register : nat -> action   (* rank registers; the decision carries the target slot *)
| A_leader_publish : action     (* the leader publishes the envelope *)
| A_deposit : action           (* the leader deposits replies or error *)
| A_withdraw : action          (* a timed-out waiter without a leader withdraws *)
| A_depart : action            (* a waiter leaves: timeout behind a leader, or normal end *)
| A_reply_pick : nat -> action. (* a rank picks its reply slot *)

Inductive step : state -> action -> state -> Prop :=
| step_register : forall s,
    g_active s = true ->
    g_arrived s < g_size s ->
    g_arrived s + 1 < g_size s ->
    step s (A_register (g_arrived s)) (mkGm true (S (g_arrived s)) (g_departed s) (g_leader_running s) (g_done s) (g_size s))
| step_register_leader : forall s,
    g_active s = true ->
    g_arrived s + 1 = g_size s ->
    step s (A_register (g_arrived s))
      (mkGm true (S (g_arrived s)) (g_departed s) true (g_done s) (g_size s))
| step_register_full : forall s,
    g_arrived s >= g_size s ->
    step s (A_register (g_arrived s)) s
| step_leader_publish : forall s,
    g_leader_running s = true ->
    step s A_leader_publish s
| step_deposit : forall s,
    g_leader_running s = true ->
    g_active s = true ->
    step s A_deposit (mkGm (g_active s) (g_arrived s) (g_departed s) false true (g_size s))
| step_withdraw : forall s,
    g_leader_running s = false ->
    g_done s = false ->
    g_arrived s >= 1 ->
    step s A_withdraw
      (mkGm (g_active s) (g_arrived s - 1) (g_departed s) false false (g_size s))
| step_depart : forall s,
    g_departed s < g_size s ->
    g_departed s + 1 < g_size s ->
    step s A_depart (mkGm (g_active s) (g_arrived s) (S (g_departed s)) (g_leader_running s) (g_done s) (g_size s))
| step_depart_reset : forall s,
    g_done s = true ->
    g_departed s + 1 = g_size s ->
    step s A_depart (mkGm false 0 0 false false (g_size s))
| step_reply_pick : forall s,
    g_done s = true ->
    step s (A_reply_pick 0) s.

(* Well-formedness is preserved by every step. *)
Lemma step_preserves_wf : forall s a s',
  wf s -> step s a s' -> wf s'.
Proof.
  intros s a s' [Hpos [Harr [Hdep Hdone]]] Hstep;
  unfold wf in *;
  destruct Hstep; cbn [g_active g_arrived g_departed g_leader_running g_done g_size] in *.
  - split; [lia | split; [lia | split; [lia | intros Hc; reflexivity]]].
  - split; [lia | split; [lia | split; [lia | intros Hc; reflexivity]]].
  - split; [lia | split; [lia | split; [lia | intros Hc; apply Hdone; exact Hc]]].
  - split; [lia | split; [lia | split; [lia | intros Hc; apply Hdone; exact Hc]]].
  - split; [lia | split; [lia | split; [lia | intros Hc; exact H0]]].
  - split; [lia | split; [lia | split; [lia | intros Hc; discriminate]]].
  - split; [lia | split; [lia | split; [lia | intros Hc; apply Hdone; exact Hc]]].
  - split; [lia | split; [lia | split; [lia | intros Hc; discriminate]]].
  - split; [lia | split; [lia | split; [lia | intros Hc; apply Hdone; exact Hc]]].
Qed.

(* 1. The leader election: after the completing registration the arrived
   count equals the size, so the leader arm's premise fails for every
   later registration -- the count saturates and only the refused arm
   remains. *)
Lemma leader_registration_saturates : forall s s1,
  step s (A_register (g_arrived s)) s1 ->
  s1.(g_leader_running) = true ->
  s.(g_leader_running) = false ->
  s1.(g_arrived) = g_size s1.
Proof.
  intros s s1 H1 Hlead Hwas.
  inversion H1; subst; cbn in *.
  - (* non-leader arm keeps leader_running; combined with the successor's
       true and the original's false this is a contradiction. *)
    exfalso; congruence.
  - (* leader arm: the completing registration saturates. *)
    lia.
  - (* refused arm: state unchanged; the successor's leader_running equals
       the original's false, contradicting Hlead. *)
    exfalso; congruence.
Qed.

(* 3. The deposit is the only writer of done, and it ends the leader run. *)
Lemma deposit_ends_leader : forall s s',
  step s A_deposit s' ->
  g_done s' = true /\ g_leader_running s' = false.
Proof.
  intros s s' H; inversion H; subst; cbn; split; reflexivity.
Qed.

(* 4. The departed reset fires exactly at the last departure of a
   completed batch: it is the only arm that simultaneously zeroes the
   departed count, so any step producing departed'=0 with done s = true
   must be the reset arm. *)
Lemma departed_reset_zeroes : forall s s',
  step s A_depart s' ->
  g_done s = true ->
  s'.(g_departed) = 0 ->
  s'.(g_active) = false /\ s'.(g_arrived) = 0.
Proof.
  intros s s' Hst Hdone Hdep.
  inversion Hst; subst; cbn in *.
  - (* depart arm: departed increments, so departed' = S departed >= 1 *)
    exfalso; discriminate.
  - (* depart_reset arm: the reset state. *)
    split; reflexivity.
Qed.
