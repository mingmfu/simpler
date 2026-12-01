(* Low-level encoding of the transport credit decisions. *)

From Stdlib Require Import Arith.PeanoNat Lia.
From SimplerTransportCredit Require Import TpHigh.

Record state : Type := mkTl {
  k_max : nat;
  k_pending : nat;
  k_queue : nat
}.

Definition wf (l : state) : Prop := k_pending l <= k_max l.

Definition encode_state (l : state) : TpHigh.state :=
  TpHigh.mkTp l.(k_max) l.(k_pending) l.(k_queue).

Inductive low_step : state -> TpHigh.action -> state -> Prop :=
| low_enqueue : forall (m p q b : nat),
    b <= m - p ->
    low_step (mkTl m p q) (A_enqueue b) (mkTl m (p + b) (S q))
| low_enqueue_refused : forall (m p q b : nat),
    b > m - p ->
    low_step (mkTl m p q) (A_enqueue b) (mkTl m p q)
| low_complete : forall (m p q b : nat),
    b > 0 -> b <= p ->
    low_step (mkTl m p q) (A_complete b) (mkTl m (p - b) q)
| low_complete_refused : forall (m p q : nat),
    low_step (mkTl m p q) (A_complete 0) (mkTl m p q)
| low_poll_take : forall (m p q : nat),
    q > 0 ->
    low_step (mkTl m p q) (A_poll true) (mkTl m p (q - 1))
| low_poll_none : forall (m p q : nat),
    low_step (mkTl m p q) (A_poll false) (mkTl m p q).

Theorem low_step_correspondence : forall (l : state) (act : TpHigh.action) (l' : state),
  low_step l act l' ->
  TpHigh.step (encode_state l) act (encode_state l').
Proof.
  intros l act l' H; unfold encode_state in *; inversion H; subst; simpl in *.
  - apply TpHigh.step_enqueue; assumption.
  - apply TpHigh.step_enqueue_refused; assumption.
  - apply TpHigh.step_complete; assumption.
  - apply TpHigh.step_complete_refused.
  - apply TpHigh.step_poll_take; assumption.
  - apply TpHigh.step_poll_none.
Qed.

Theorem low_step_preserves_wf : forall (l : state) (act : TpHigh.action) (l' : state),
  wf l -> low_step l act l' -> wf l'.
Proof.
  intros l act l' Hw H; unfold wf, encode_state in *; inversion H; subst; simpl in *; lia.
Qed.

(* Executable encoding for the extraction oracle. Codes: 1 enqueued,
   2 refused (over budget), 3 settled, 4 unknown-ticket noop, 5 took,
   6 poll-none. *)
Definition low_step_fn (l : state) (act : TpHigh.action) : option (state * nat) :=
  match act with
  | A_enqueue b =>
      if Nat.leb b (l.(k_max) - l.(k_pending))
      then Some (mkTl l.(k_max) (l.(k_pending) + b) (S l.(k_queue)), 1)
      else Some (l, 2)
  | A_complete b =>
      if Nat.eqb b 0 then Some (l, 4)
      else if Nat.leb b l.(k_pending)
           then Some (mkTl l.(k_max) (l.(k_pending) - b) l.(k_queue), 3)
           else Some (l, 4)
  | A_poll true =>
      if Nat.ltb 0 l.(k_queue)
      then Some (mkTl l.(k_max) l.(k_pending) (l.(k_queue) - 1), 5)
      else Some (l, 6)
  | A_poll false => Some (l, 6)
  end.
