(*
 * Low-level encoding of the verified ThreadCompletionGate: the physical SC
 * atomics of the Verus core (src/common/verified/completion_gate_verified.rs)
 * as a state machine, plus the step correspondence into High.v.
 *
 * The Low state carries the wrapping-i32 arrival counter within its
 * non-wrapping domain (the refinement's domain boundary: reaching 2^31
 * arrivals on one round is physically unreachable under the C++ calling
 * convention of one arrival per participant per round) and the monotone
 * state byte 0..3 exactly as the Verus core stores it:
 *   0 initial, 1 elected, 2 published, 3 claimed.
 *
 * Transitions mirror the Verus core one-to-one:
 *   arrive = fetch_add_wrapping; elect/publish/claim = guarded CAS steps
 *   whose success preconditions are exactly the compare_exchange prevalues.
 *)

Require Import Stdlib.micromega.Lia.
Require Import High.

Module Low.

(* Physical state: fixed participant count, arrival counter, state byte. *)
Record state : Type := mkLow {
  l_participants : nat;
  l_counter : nat;
  l_byte : nat
}.

Definition wf (l : state) : Prop :=
  0 < l.(l_participants)
  /\ l.(l_counter) < 2147483647   (* i32 non-wrapping domain, see the header *)
  /\ l.(l_byte) <= 3.

Definition action := High.action.

Inductive low_step : state -> action -> state -> Prop :=
| low_arrive : forall l,
    l.(l_counter) < 2147483646 ->
    low_step l High.A_arrive
      (mkLow l.(l_participants) (S l.(l_counter)) l.(l_byte))
| low_elect_ok : forall l,
    l.(l_counter) = l.(l_participants) - 1 ->
    l.(l_byte) = 0 ->
    low_step l High.A_elect (mkLow l.(l_participants) l.(l_counter) 1)
| low_elect_refuse : forall l,
    l.(l_byte) <> 0 ->
    low_step l High.A_elect l
| low_publish_ok : forall l,
    l.(l_byte) = 1 ->
    low_step l High.A_publish (mkLow l.(l_participants) l.(l_counter) 2)
| low_publish_refuse : forall l,
    l.(l_byte) <> 1 ->
    low_step l High.A_publish l
| low_claim_ok : forall l,
    l.(l_byte) = 2 ->
    low_step l High.A_claim (mkLow l.(l_participants) l.(l_counter) 3)
| low_claim_refuse : forall l,
    l.(l_byte) <> 2 ->
    low_step l High.A_claim l.

(* Encoding of Low states into the High machine. *)
Definition encode_state (l : state) : High.state :=
  High.mkState l.(l_participants) l.(l_counter) l.(l_byte).

Definition encode_action (a : action) : High.action := a.

(* The observable result of a Low step is the successor High state. *)
Definition encode_result (l' : state) : High.state := encode_state l'.

(* Step correspondence: every Low transition is a High step on the encoded
   states. With High's success_iff lemmas this carries the exactly-once
   arguments down to the physical CAS preconditions. *)
Theorem low_step_correspondence : forall l a l',
  low_step l a l' ->
  High.step (encode_state l) (encode_action a) (encode_state l').
Proof.
  intros l a l' H; destruct H; simpl; unfold encode_state, encode_action; simpl.
  - apply High.step_arrive.
  - apply High.step_elect_ok; assumption.
  - apply High.step_elect_refuse; assumption.
  - apply High.step_publish_ok; assumption.
  - apply High.step_publish_refuse; assumption.
  - apply High.step_claim_ok; assumption.
  - apply High.step_claim_refuse; assumption.
Qed.

(* Exactly-once, mechanically, on the physical encoding: a successful Low
   elect (a step that moves the state) forces byte = 1 on the successor, so a
   later elect can only refuse. Same shape for publish and claim. *)
Corollary low_elect_at_most_once : forall l l1 l1',
  low_step l High.A_elect l1 ->
  l1 <> l ->
  low_step l1 High.A_elect l1' ->
  l1' = l1.
Proof.
  intros l l1 l1' H1 Hne H2.
  assert (Hb1 : l1.(l_byte) = 1).
  { inversion H1; subst.
    - (* ok arm: successor byte = 1 *) reflexivity.
    - (* refuse arm: successor unchanged, contradicting l1 <> l *)
      exfalso; apply Hne; reflexivity. }
  inversion H2; subst.
  - (* ok arm: needs byte(l1) = 0, contradicting Hb1 *)
    exfalso; congruence.
  - (* refuse arm: successor unchanged *) reflexivity.
Qed.

Corollary low_publish_at_most_once : forall l l1 l1',
  low_step l High.A_publish l1 ->
  l1 <> l ->
  low_step l1 High.A_publish l1' ->
  l1' = l1.
Proof.
  intros l l1 l1' H1 Hne H2.
  assert (Hb1 : l1.(l_byte) = 2).
  { inversion H1; subst.
    - reflexivity.
    - exfalso; apply Hne; reflexivity. }
  inversion H2; subst.
  - exfalso; congruence.
  - reflexivity.
Qed.

Corollary low_claim_at_most_once : forall l l1 l1',
  low_step l High.A_claim l1 ->
  l1 <> l ->
  low_step l1 High.A_claim l1' ->
  l1' = l1.
Proof.
  intros l l1 l1' H1 Hne H2.
  assert (Hb1 : l1.(l_byte) = 3).
  { inversion H1; subst.
    - reflexivity.
    - exfalso; apply Hne; reflexivity. }
  inversion H2; subst.
  - exfalso; congruence.
  - reflexivity.
Qed.

End Low.
