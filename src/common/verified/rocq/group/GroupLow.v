(*
 * Low-level encoding of the MpiGroupMailboxChannel batch rendezvous: the
 * active/arrived/departed/leader/done flags exactly as the C++ channel
 * stores them, the relational step mirroring the verified decisions, and
 * the correspondence into GroupHigh.v.
 *)

From Stdlib Require Import Arith.PeanoNat Lia.
From SimplerGroupMailbox Require Import GroupHigh.

Record state : Type := mkGl {
  l_active : bool;
  l_arrived : nat;
  l_departed : nat;
  l_leader : bool;
  l_done : bool;
  l_size : nat
}.

Definition wf (l : state) : Prop :=
  0 < l.(l_size)
  /\ l.(l_arrived) <= l.(l_size)
  /\ l.(l_departed) <= l.(l_size)
  /\ (l.(l_done) = true -> l.(l_active) = true).

Definition encode_state (l : state) : GroupHigh.state :=
  GroupHigh.mkGm l.(l_active) l.(l_arrived) l.(l_departed) l.(l_leader) l.(l_done) l.(l_size).

Definition encode_action (a : action) : action := a.

Definition encode_result (l' : state) : GroupHigh.state := encode_state l'.

Inductive low_step : state -> action -> state -> Prop :=
| low_register : forall l,
    l_active l = true ->
    l_arrived l < l_size l ->
    l_arrived l + 1 < l_size l ->
    low_step l (A_register (l_arrived l))
      (mkGl true (S (l_arrived l)) (l_departed l) (l_leader l) (l_done l) (l_size l))
| low_register_leader : forall l,
    l_active l = true ->
    l_arrived l + 1 = l_size l ->
    low_step l (A_register (l_arrived l))
      (mkGl true (S (l_arrived l)) (l_departed l) true (l_done l) (l_size l))
| low_register_full : forall l,
    l_arrived l >= l_size l ->
    low_step l (A_register (l_arrived l)) l
| low_deposit : forall l,
    l_leader l = true ->
    l_active l = true ->
    low_step l A_deposit (mkGl (l_active l) (l_arrived l) (l_departed l) false true (l_size l))
| low_withdraw : forall l,
    l_leader l = false ->
    l_done l = false ->
    l_arrived l >= 1 ->
    low_step l A_withdraw
      (mkGl (l_active l) (l_arrived l - 1) (l_departed l) false false (l_size l))
| low_depart : forall l,
    l_departed l < l_size l ->
    l_departed l + 1 < l_size l ->
    low_step l A_depart
      (mkGl (l_active l) (l_arrived l) (S (l_departed l)) (l_leader l) (l_done l) (l_size l))
| low_depart_reset : forall l,
    l_done l = true ->
    l_departed l + 1 = l_size l ->
    low_step l A_depart (mkGl false 0 0 false false (l_size l)).

(* Every Low transition is a High step on the encoded states. *)
Theorem low_step_correspondence : forall l a l',
  low_step l a l' ->
  GroupHigh.step (encode_state l) (encode_action a) (encode_state l').
Proof.
  intros l a l' H; unfold encode_state, encode_action in *.
  inversion H as
    [ l0 Hall Hlt Hlt2 | l0 Hall Heq | l0 Hge
    | l0 Hlead Hact | l0 Hlead2 Hdone2 Hge2
    | l0 Hlt3 Hlt4 | l0 Hdone3 Heq3 ]; subst; cbn in *.
  - apply GroupHigh.step_register; [exact Hall | exact Hlt | exact Hlt2].
  - apply GroupHigh.step_register_leader; [exact Hall | exact Heq].
  - apply GroupHigh.step_register_full; exact Hge.
  - apply GroupHigh.step_deposit; [exact Hlead | exact Hact].
  - apply GroupHigh.step_withdraw; [exact Hlead2 | exact Hdone2 | exact Hge2].
  - apply GroupHigh.step_depart; [exact Hlt3 | exact Hlt4].
  - apply GroupHigh.step_depart_reset; [exact Hdone3 | exact Heq3].
Qed.

(* Well-formedness is preserved on the Low side. *)
Theorem low_step_preserves_wf : forall l a l',
  wf l -> low_step l a l' -> wf l'.
Proof.
  intros l a l' Hw H.
  destruct Hw as [Hpos [Harr [Hdep Hdact]]]; unfold wf in *.
  inversion H as
    [ l0 Hall Hlt Hlt2 | l0 Hall Heq | l0 Hge
    | l0 Hlead Hact | l0 Hlead2 Hdone2 Hge2
    | l0 Hlt3 Hlt4 | l0 Hdone3 Heq3 ]; subst;
  cbn [l_active l_arrived l_departed l_leader l_done l_size] in *.
  - split; [lia | split; [lia | split; [lia | reflexivity]]].
  - split; [lia | split; [lia | split; [lia | reflexivity]]].
  - split; [lia | split; [lia | split; [lia | exact Hdact]]].
  - split; [lia | split; [lia | split; [lia | intros Hc; exact Hact]]].
  - split; [lia | split; [lia | split; [lia | intros Hc; discriminate]]].
  - split; [lia | split; [lia | split; [lia | exact Hdact]]].
  - split; [lia | split; [lia | split; [lia | intros Hc; discriminate]]].
Qed.

(* The leader saturation property on the encoding: after the completing
   registration the arrived count equals the size. *)
Theorem low_leader_registration_saturates : forall l l1,
  low_step l (A_register (l_arrived l)) l1 ->
  l1.(l_leader) = true ->
  l.(l_leader) = false ->
  l1.(l_arrived) = l1.(l_size).
Proof.
  intros l l1 H1 Hlead Hwas.
  inversion H1; subst; cbn in *.
  - exfalso; congruence.
  - lia.
  - exfalso; congruence.
Qed.

(* The last departure of a completed batch resets the encoding. *)
Theorem low_departed_reset_zeroes : forall l l1,
  low_step l A_depart l1 ->
  l.(l_done) = true ->
  l1.(l_departed) = 0 ->
  l1.(l_active) = false /\ l1.(l_arrived) = 0.
Proof.
  intros l l1 H Hdone Hdep.
  inversion H; subst; cbn in *.
  - exfalso; discriminate.
  - split; reflexivity.
Qed.

(* Executable encoding for the extraction oracle. Result codes:
   0 waited-prior/open, 1 registered, 2 registered-and-leader, 3 refused
   (full), 4 deposited, 5 withdrew, 6 departed, 7 reset, 8 noop. *)
Definition low_step_fn (l : state) (a : action) : option (state * nat) :=
  match a with
  | A_register _ =>
      if Nat.leb (l_size l) (l_arrived l)
      then Some (l, 3)
      else if Nat.eqb (l_arrived l + 1) (l_size l)
      then Some (mkGl true (S (l_arrived l)) (l_departed l) true (l_done l) (l_size l), 2)
      else Some (mkGl true (S (l_arrived l)) (l_departed l) (l_leader l) (l_done l) (l_size l), 1)
  | A_leader_publish =>
      if Bool.eqb (l_leader l) true
      then Some (l, 0)
      else Some (l, 8)
  | A_deposit =>
      if Bool.eqb (l_leader l) true
      then (if Bool.eqb (l_active l) true
            then Some (mkGl (l_active l) (l_arrived l) (l_departed l) false true (l_size l), 4)
            else Some (l, 8))
      else Some (l, 8)
  | A_withdraw =>
      if Bool.eqb (l_leader l) false
      then (if Bool.eqb (l_done l) false
            then (if Nat.leb 1 (l_arrived l)
                  then Some (mkGl (l_active l) (l_arrived l - 1) (l_departed l) false false (l_size l), 5)
                  else Some (l, 8))
            else Some (l, 8))
      else Some (l, 8)
  | A_depart =>
      if Nat.ltb (l_departed l) (l_size l)
      then (if Nat.eqb (l_departed l + 1) (l_size l)
            then (if Bool.eqb (l_done l) true
                  then Some (mkGl false 0 0 false false (l_size l), 7)
                  else Some (mkGl (l_active l) (l_arrived l) (S (l_departed l)) (l_leader l) (l_done l) (l_size l), 6))
            else Some (mkGl (l_active l) (l_arrived l) (S (l_departed l)) (l_leader l) (l_done l) (l_size l), 6))
      else Some (l, 8)
  | A_reply_pick _ =>
      if Bool.eqb (l_done l) true
      then Some (l, 8)
      else Some (l, 8)
  end.
