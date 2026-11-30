(*
 * High-level semantics of the fatal-shutdown latch: publish fatal teardown
 * before publishing run completion. A thread that observes `completed`
 * with acquire is guaranteed to observe `fatal_started` too, so it cannot
 * enter the healthy per-thread shutdown path for a fatal run and race the
 * emergency broadcast; the exchange elects exactly one caller to run it.
 *
 * The protocol contract proven here:
 *  - completed implies fatal (the publication order), preserved by every
 *    step including the single-threaded rearm;
 *  - the first-election is exactly-once: only the exchange that moves
 *    fatal from false to true returns first, and it is the only one;
 *  - the completion store is admitted only when fatal is already visible.
 *
 * The Low side (FatalLow.v) encodes the two physical booleans and the FFI
 * decisions; the Verus core (lifecycle_core.rs) carries the same decisions
 * at the snapshot level.
 *)

From Stdlib Require Import Arith.PeanoNat Lia.

Record state : Type := mkState {
  fatal    : bool;
  completed : bool;
  first_taken : bool    (* the broadcast right was already elected *)
}.

Definition wf (s : state) : Prop :=
  (completed s = true -> fatal s = true)
  /\ (first_taken s = true -> fatal s = true).

Inductive action : Type :=
| A_exchange : action   (* the exchange on fatal_started *)
| A_complete  : action  (* the guarded completion store *)
| A_rearm.               (* the single-threaded reset *)

Inductive step : state -> action -> state -> Prop :=
| step_exchange_first : forall s,
    fatal s = false ->
    step s A_exchange
      (mkState true (completed s) true)
| step_exchange_repeat : forall s,
    fatal s = true ->
    step s A_exchange s
| step_complete_ok : forall s,
    fatal s = true ->
    completed s = false ->
    step s A_complete (mkState (fatal s) true (first_taken s))
| step_complete_refused : forall s,
    fatal s = false ->
    step s A_complete s
| step_complete_twice : forall s,
    completed s = true ->
    step s A_complete s
| step_rearm : forall s,
    step s A_rearm (mkState false false false).

(* Well-formedness is preserved by every step. *)
Theorem step_preserves_wf : forall s a s',
  wf s -> step s a s' -> wf s'.
Proof.
  intros s a s' [Hcf Htf] H; unfold wf in *;
  destruct H; cbn [fatal completed first_taken] in *.
  - (* exchange first: fatal is true in the successor *)
    split; intros Hc; reflexivity.
  - (* exchange repeat: unchanged *)
    split; [intros Hc; apply Hcf; exact Hc | intros Hc; apply Htf; exact Hc].
  - (* complete ok: fatal s = true holds by the step premise *)
    split; intros Hc; exact H.
  - (* complete refused: unchanged *)
    split; [intros Hc; apply Hcf; exact Hc | intros Hc; apply Htf; exact Hc].
  - (* complete twice: unchanged *)
    split; [intros Hc; apply Hcf; exact Hc | intros Hc; apply Htf; exact Hc].
  - (* rearm: everything false *)
    split; intros Hc; discriminate.
Qed.

(* 1. The publication order: completed implies fatal. *)
Theorem completed_implies_fatal : forall s a s',
  wf s -> step s a s' -> completed s' = true -> fatal s' = true.
Proof.
  intros s a s' Hw H Hc.
  pose proof (step_preserves_wf s a s' Hw H) as Hwf.
  apply (proj1 Hwf); exact Hc.
Qed.

(* 2. The first-election: the unique step that sets first_taken. *)
Theorem exchange_first_iff : forall s s1,
  (step s A_exchange s1 /\ s1 <> s /\ first_taken s1 = true)
  <-> (fatal s = false /\ s1 = mkState true (completed s) true).
Proof.
  intros s s1; split.
  - intros [Hst [Hne Hft]]; inversion Hst; subst.
    + repeat split; try assumption; reflexivity.
    + exfalso; apply Hne; reflexivity.
  - intros [Hf Heq]; subst s1; split.
    + apply step_exchange_first; exact Hf.
    + split.
      * intro Heq2.
        assert (fatal s = true) as Hbad.
        { apply (f_equal fatal) in Heq2; simpl in Heq2; symmetry; exact Heq2. }
        rewrite Hf in Hbad; discriminate.
      * reflexivity.
Qed.

Theorem first_elected_at_most_once : forall s s1 s1',
  step s A_exchange s1 ->
  s1 <> s ->
  step s1 A_exchange s1' ->
  s1' = s1.
Proof.
  intros s s1 s1' H1 Hne H2.
  inversion H1; subst.
  - (* first exchange: successor has fatal = true, so a later exchange
       can only take the repeat arm *)
    inversion H2; subst; cbn in *; try reflexivity.
    all: exfalso; discriminate.
  - exfalso; apply Hne; reflexivity.
Qed.

(* 3. The completion gate: admitted only when fatal is visible, refused
   otherwise, and a second completion is a no-op. *)
Theorem complete_requires_fatal : forall s s',
  step s A_complete s' ->
  s' <> s ->
  fatal s = true /\ completed s' = true.
Proof.
  intros s s' H Hne; inversion H; subst; cbn in *.
  - split; [exact H0 | reflexivity].
  - exfalso; apply Hne; reflexivity.
  - exfalso; apply Hne; reflexivity.
Qed.

(* 4. The rearm returns to the fully disarmed state. *)
Theorem rearm_disarms : forall s s',
  step s A_rearm s' ->
  s' = mkState false false false.
Proof.
  intros s s' H; inversion H; subst; reflexivity.
Qed.
