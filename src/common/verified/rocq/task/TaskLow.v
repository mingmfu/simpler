(* Low-level encoding of the task-lifecycle decisions: the physical code
   and counters, the relational step, and the correspondence. *)

From Stdlib Require Import Arith.PeanoNat Lia.
From SimplerTaskLifecycle Require Import TaskHigh.

Record state : Type := mkTl {
  cstate : nat;
  c_fanin_count : nat;
  c_fanin_released : nat;
  c_fanout_total : nat;
  c_fanout_released : nat;
  c_active : nat
}.

Definition wf (l : state) : Prop :=
  c_fanin_released l <= c_fanin_count l /\ c_fanout_released l <= c_fanout_total l + 1.

Definition encode_state (l : state) : TaskHigh.state :=
  TaskHigh.mkTk l.(cstate) l.(c_fanin_count) l.(c_fanin_released)
    l.(c_fanout_total) l.(c_fanout_released) l.(c_active).

Inductive low_step : state -> TaskHigh.action -> state -> Prop :=
| low_release_fanin : forall (t fc fr ft for_ a : nat),
    fr < fc ->
    low_step (mkTl t fc fr ft for_ a) A_release_fanin (mkTl t fc (S fr) ft for_ a)
| low_mark_ready : forall (fc fr ft for_ a : nat),
    fr >= fc ->
    low_step (mkTl 1 fc fr ft for_ a) A_mark_ready (mkTl 2 fc fr ft for_ a)
| low_claim_failure : forall (fc fr ft for_ a cur : nat),
    (cur = 1 \/ cur = 2 \/ cur = 7) ->
    low_step (mkTl cur fc fr ft for_ a) (A_claim_failure cur) (mkTl 5 fc fr ft for_ a)
| low_claim_dispatch : forall (fc fr ft for_ a : nat),
    low_step (mkTl 2 fc fr ft for_ a) A_claim_dispatch (mkTl 3 fc fr ft for_ a)
| low_consume : forall (t fc fr ft for_ a : nat),
    for_ >= ft + 1 ->
    (t = 4 \/ t = 5) ->
    low_step (mkTl t fc fr ft for_ a) A_consume (mkTl 6 fc fr ft for_ a)
| low_decrement : forall (t fc fr ft for_ a : nat),
    a > 0 ->
    low_step (mkTl t fc fr ft for_ a) A_decrement (mkTl t fc fr ft for_ (a - 1)).

Theorem low_step_correspondence : forall (l : state) (act : TaskHigh.action) (l' : state),
  low_step l act l' ->
  TaskHigh.step (encode_state l) act (encode_state l').
Proof.
  intros l act l' H; unfold encode_state in *; inversion H; subst; simpl in *.
  - apply TaskHigh.step_release_fanin; assumption.
  - apply TaskHigh.step_mark_ready; assumption.
  - apply TaskHigh.step_claim_failure; assumption.
  - apply TaskHigh.step_claim_dispatch.
  - apply TaskHigh.step_consume; assumption.
  - apply TaskHigh.step_decrement; assumption.
Qed.

Theorem low_step_preserves_wf : forall (l : state) (act : TaskHigh.action) (l' : state),
  wf l -> low_step l act l' -> wf l'.
Proof.
  intros l act l' Hw H; unfold wf, encode_state in *; inversion H; subst; simpl in *.
  all: split; lia.
Qed.

(* Executable encoding for the extraction oracle. Codes: 1 released,
   2 ready, 3 claimed-failed, 4 dispatched, 5 consumed, 6 decremented,
   0 refused. *)
Definition low_step_fn (l : state) (act : TaskHigh.action) : option (state * nat) :=
  match act with
  | A_release_fanin =>
      if Nat.ltb l.(c_fanin_released) l.(c_fanin_count)
      then Some (mkTl l.(cstate) l.(c_fanin_count) (S l.(c_fanin_released))
                   l.(c_fanout_total) l.(c_fanout_released) l.(c_active), 1)
      else Some (l, 0)
  | A_mark_ready =>
      if Nat.eqb l.(cstate) 1
      then (if Nat.leb l.(c_fanin_count) l.(c_fanin_released)
            then Some (mkTl 2 l.(c_fanin_count) l.(c_fanin_released)
                         l.(c_fanout_total) l.(c_fanout_released) l.(c_active), 2)
            else Some (l, 0))
      else Some (l, 0)
  | A_claim_failure cur =>
      if Nat.eqb l.(cstate) cur
      then (if (Nat.eqb cur 1 || Nat.eqb cur 2 || Nat.eqb cur 7)%bool
            then Some (mkTl 5 l.(c_fanin_count) l.(c_fanin_released)
                         l.(c_fanout_total) l.(c_fanout_released) l.(c_active), 3)
            else Some (l, 0))
      else Some (l, 0)
  | A_claim_dispatch =>
      if Nat.eqb l.(cstate) 2
      then Some (mkTl 3 l.(c_fanin_count) l.(c_fanin_released)
                   l.(c_fanout_total) l.(c_fanout_released) l.(c_active), 4)
      else Some (l, 0)
  | A_consume =>
      if Nat.leb (l.(c_fanout_total) + 1) l.(c_fanout_released)
      then (if (Nat.eqb l.(cstate) 4 || Nat.eqb l.(cstate) 5)%bool
            then Some (mkTl 6 l.(c_fanin_count) l.(c_fanin_released)
                         l.(c_fanout_total) l.(c_fanout_released) l.(c_active), 5)
            else Some (l, 0))
      else Some (l, 0)
  | A_decrement =>
      if Nat.ltb 0 l.(c_active)
      then Some (mkTl l.(cstate) l.(c_fanin_count) l.(c_fanin_released)
                   l.(c_fanout_total) l.(c_fanout_released) (l.(c_active) - 1), 6)
      else Some (l, 0)
  end.
