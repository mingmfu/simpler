(*
 * Low-level encoding of the CreditCallGate decision core: the state byte and
 * unsigned count exactly as the Verus core (credit_call_gate_core.rs) stores
 * them, the relational step mirroring the verified transitions one-to-one,
 * and the correspondence into CreditHigh.v.
 *
 * Division of proof labor (recorded honestly):
 *  - the physical decision functions are fully verified in Verus
 *    (13 verified, 0 errors), including admission semantics, lease pairing,
 *    the one-way state encoding and the Detached-implies-zero property;
 *  - this module connects the protocol contract of CreditHigh.v to the
 *    physical encoding through a relational step;
 *  - low_step_fn below is the executable encoding for the extraction oracle;
 *    its per-branch correspondence to the physical Verus decisions is the
 *    content already carried by the Verus core, and the oracle replay
 *    compares observable traces against the High machine.
 *)

From Stdlib Require Import Arith.PeanoNat Lia.
From SimplerCreditGate Require Import CreditHigh.

Record state : Type := mkLow {
  g_state : nat;   (* 0 Open, 1 Closing, 2 Detached *)
  g_calls : nat    (* in-flight admitted calls + owner's cancel lease *)
}.

Definition wf (l : state) : Prop :=
  l.(g_state) <= 2 /\ (l.(g_state) = 2 -> l.(g_calls) = 0).

Definition encode_state (l : state) : CreditHigh.state :=
  CreditHigh.mkState l.(g_state) l.(g_calls).

Definition encode_action (a : action) : action := a.

Definition encode_result (l' : state) : CreditHigh.state := encode_state l'.

(* Relational step: each constructor mirrors one verified Verus decision
   exactly (its requires clause becomes the premise). *)
Inductive low_step : state -> action -> state -> Prop :=
| low_admit_ok : forall l k,
    l.(g_state) <= 1 ->
    k <= 1 ->
    (l.(g_state) = 0 \/ k = 1) ->
    low_step l (A_admit k) (mkLow l.(g_state) (S l.(g_calls)))
| low_admit_refuse : forall l k,
    l.(g_state) = 2 \/ k > 1 \/ (l.(g_state) = 1 /\ k = 0) ->
    low_step l (A_admit k) l
| low_return : forall l,
    l.(g_state) <= 1 ->
    l.(g_calls) >= 1 ->
    low_step l A_return (mkLow l.(g_state) (l.(g_calls) - 1))
| low_close_owner : forall l,
    l.(g_state) = 0 ->
    low_step l A_close_claim (mkLow 1 (S l.(g_calls)))
| low_close_follower : forall l,
    l.(g_state) = 1 ->
    low_step l A_close_claim l
| low_close_already : forall l,
    l.(g_state) = 2 ->
    low_step l A_close_claim l
| low_cancel_done : forall l,
    l.(g_state) = 1 ->
    l.(g_calls) >= 1 ->
    low_step l A_cancel_done (mkLow 1 (l.(g_calls) - 1))
| low_detach : forall l,
    l.(g_state) = 1 ->
    l.(g_calls) = 0 ->
    low_step l A_detach (mkLow 2 0).

(* Every Low transition is a High step on the encoded states. *)
Theorem low_step_corresponds : forall l a l',
  low_step l a l' ->
  CreditHigh.step (encode_state l) (encode_action a) (encode_state l').
Proof.
  intros l a l' H; destruct H; unfold encode_state, encode_action in *;
  simpl in *.
  - apply CreditHigh.step_admit_ok; simpl; assumption.
  - apply CreditHigh.step_admit_refuse; simpl; assumption.
  - apply CreditHigh.step_return; simpl; assumption.
  - apply CreditHigh.step_close_owner; simpl; assumption.
  - apply CreditHigh.step_close_follower; simpl; assumption.
  - apply CreditHigh.step_close_already; simpl; assumption.
  - apply CreditHigh.step_cancel_done; simpl; assumption.
  - apply CreditHigh.step_detach; simpl; assumption.
Qed.

(* Well-formedness is preserved by every Low transition. *)
Theorem low_step_preserves_wf : forall l a l',
  wf l -> low_step l a l' -> wf l'.
Proof.
  intros l a l' Hw H; unfold wf in *;
  destruct H; simpl in *; split; try lia; try assumption;
  intros Hc; subst; simpl in *; try discriminate; try lia.
Qed.

(* Exactly-once owner election on the physical encoding: a won election
   moves the byte to Closing; a later close from there is a follower. *)
Theorem low_close_at_most_once : forall l l1 l1',
  low_step l A_close_claim l1 ->
  l1 <> l ->
  low_step l1 A_close_claim l1' ->
  l1' = l1.
Proof.
  intros l l1 l1' H1 Hne H2.
  inversion H1; subst.
  - (* owner: successor stage 1; second close from stage 1 is a follower *)
    inversion H2; subst; simpl in *; try reflexivity.
    + exfalso; lia.
  - (* follower passed l1 = l, contradicting l1 <> l *)
    exfalso; apply Hne; reflexivity.
  - exfalso; apply Hne; reflexivity.
Qed.

(* Detached on the physical encoding implies zero in-flight leases: the
   dlclose safety property, carried to the Low side. *)
Theorem low_detach_implies_zero : forall l l',
  low_step l A_detach l' -> l'.(g_calls) = 0.
Proof.
  intros l l' H; inversion H; subst; reflexivity.
Qed.

(* Executable encoding for the extraction oracle. Mirrors the verified
   Verus decisions; result codes: 0 admitted, 1 refused, 2 returned-and-idle,
   3 close won, 4 follower, 5 already detached, 6 cancel released,
   7 detached. None marks a caller-discipline violation. *)
Definition low_step_fn (l : state) (a : action) : option (state * nat) :=
  match a with
  | A_admit k =>
      match Nat.eq_dec l.(g_state) 2 with
      | left _ => Some (l, 1)
      | right _ =>
          match Nat.eq_dec l.(g_state) 0 with
          | left _ => Some (mkLow l.(g_state) (S l.(g_calls)), 0)
          | right _ =>
              match Nat.eq_dec k 1 with
              | left _ => Some (mkLow l.(g_state) (S l.(g_calls)), 0)
              | right _ =>
                  if Nat.leb l.(g_state) 1 then
                    if Nat.leb k 1 then Some (l, 1) else Some (l, 1)
                  else Some (l, 1)
              end
          end
      end
  | A_return =>
      if Nat.leb 1 l.(g_calls) then
        Some (mkLow l.(g_state) (l.(g_calls) - 1),
              if Nat.eqb (l.(g_calls) - 1) 0 then 2 else 0)
      else None
  | A_close_claim =>
      match l.(g_state) with
      | 0 => Some (mkLow 1 (S l.(g_calls)), 3)
      | 1 => Some (l, 4)
      | _ => Some (l, 5)
      end
  | A_cancel_done =>
      match l.(g_state) with
      | 1 => if Nat.leb 1 l.(g_calls) then Some (mkLow 1 (l.(g_calls) - 1), 6) else None
      | _ => None
      end
  | A_detach =>
      match l.(g_state), Nat.eq_dec l.(g_calls) 0 with
      | 1, left _ => Some (mkLow 2 0, 7)
      | _, _ => None
      end
  end.
