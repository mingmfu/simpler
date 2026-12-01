(*
 * Low-level encoding of the barrier/evacuation decisions: the count
 * and phase exactly as the shared header stores them, the relational
 * step mirroring the verified decisions, and the correspondence into
 * CommHigh.v.
 *)

From Stdlib Require Import Arith.PeanoNat Lia.
From SimplerCommBarrier Require Import CommHigh.

Record state : Type := mkBl {
  l_nranks : nat;
  l_count : nat;
  l_phase : nat;
  l_gone : nat
}.

Definition wf (l : state) : Prop :=
  0 < l_nranks l /\ l_count l <= l_nranks l /\ l_gone l <= l_nranks l.

Definition encode_state (l : state) : CommHigh.state :=
  CommHigh.mkBh l.(l_nranks) l.(l_count) l.(l_phase) l.(l_gone).

Inductive low_step : state -> CommHigh.action -> state -> Prop :=
| low_arrive_last : forall l p,
    l_count l = l_nranks l - 1 ->
    l_phase l = p ->
    low_step l (A_arrive p)
      (mkBl (l_nranks l) 0 (S p) (l_gone l))
| low_arrive_waiter : forall l p k,
    l_count l = k ->
    k < l_nranks l - 1 ->
    l_phase l = p ->
    low_step l (A_arrive p)
      (mkBl (l_nranks l) (S k) p (l_gone l))
| low_wait_passed : forall l p,
    l_phase l = S p ->
    low_step l (A_wait p) l
| low_wait_pending : forall l p,
    l_phase l = p ->
    low_step l (A_wait p) l
| low_depart_last : forall l,
    l_gone l = l_nranks l ->
    low_step l A_depart (mkBl (l_nranks l) (l_count l) (l_phase l) (l_nranks l))
| low_depart_early : forall l g,
    l_gone l = g ->
    g < l_nranks l ->
    low_step l A_depart (mkBl (l_nranks l) (l_count l) (l_phase l) (S g)).

Theorem low_step_correspondence : forall l a l',
  low_step l a l' ->
  CommHigh.step (encode_state l) a (encode_state l').
Proof.
  intros l a l' H; unfold encode_state in *.
  inversion H; cbn in *; subst;
    cbn [CommHigh.nranks CommHigh.count CommHigh.phase CommHigh.gone] in *.
  - apply CommHigh.step_arrive_last.
    + cbn; assumption.
    + cbn; reflexivity.
  - apply CommHigh.step_arrive_waiter.
    + cbn; reflexivity.
    + cbn; assumption.
    + cbn; reflexivity.
  - apply CommHigh.step_wait_passed; cbn; (try assumption); reflexivity.
  - apply CommHigh.step_wait_pending; cbn; (try assumption); reflexivity.
  - apply CommHigh.step_depart_last; cbn; (try assumption); reflexivity.
  - apply CommHigh.step_depart_early; cbn; (try assumption); reflexivity.
Qed.

Theorem low_step_preserves_wf : forall l a l',
  wf l -> low_step l a l' -> wf l'.
Proof.
  intros l a l' Hw H; unfold wf, encode_state in *.
  destruct Hw as [Hn [Hc Hg]].
  inversion H; subst;
    cbn [l_nranks l_count l_phase l_gone
         CommHigh.nranks CommHigh.count CommHigh.phase CommHigh.gone] in *;
    repeat split; (try lia); (try assumption).
Qed.

(* Executable encoding for the extraction oracle. Codes:
   arrival: 1 = last, 0 = waiter; wait: 0 = passed, 1 = timeout;
   evacuation: 0 = last (unmap+unlink), 1 = early (wait drained). *)
Definition low_step_fn (l : state) (a : CommHigh.action) : option (state * nat) :=
  match a with
  | A_arrive _ =>
      if Nat.eqb (S (l_count l)) (l_nranks l)
      then Some (mkBl (l_nranks l) 0 (S (l_phase l)) (l_gone l), 1)
      else Some (mkBl (l_nranks l) (S (l_count l)) (l_phase l) (l_gone l), 0)
  | A_wait p =>
      if Nat.eqb (l_phase l) (S p)
      then Some (l, 0)
      else Some (l, 1)
  | A_depart =>
      (* the departure compares its post-increment ticket, as the C++ does
         with `gone = fetch_add(...) + 1` *)
      if Nat.leb (l_nranks l) (S (l_gone l))
      then Some (mkBl (l_nranks l) (l_count l) (l_phase l) (l_nranks l), 0)
      else Some (mkBl (l_nranks l) (l_count l) (l_phase l) (S (l_gone l)), 1)
  end.
