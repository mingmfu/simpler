(*
 * Low-level encoding of the control-command state machine: the state
 * code, the poison bit and the pending bit exactly as the C++ struct
 * stores them, the relational step mirroring the verified decisions,
 * and the correspondence into ControlHigh.v.
 *)

From Stdlib Require Import Arith.PeanoNat Lia.
From SimplerControlCommand Require Import ControlHigh.

Record state : Type := mkCl {
  l_code : nat;        (* 0 IDLE, 1 CONTROL_REQUEST, 2 CONTROL_DONE *)
  l_poison : bool;
  l_pending : bool
}.

Definition wf (l : state) : Prop := l_code l <= 2.

Definition encode_state (l : state) : ControlHigh.state :=
  ControlHigh.mkCm l.(l_code) l.(l_poison) l.(l_pending).

Definition low_admits (l : state) (retiring : bool) : bool :=
  if l_pending l then false
  else if l_poison l then (retiring && Nat.eqb (l_code l) 0)
  else (if retiring then Nat.eqb (l_code l) 0 else true).

(* The Low step mirrors the verified decision core's arms. *)
Inductive low_step : state -> ControlHigh.action -> state -> Prop :=
| low_admit : forall l r,
    low_admits l r = true ->
    low_step l (A_admit r) (mkCl 1 (l_poison l) false)
| low_admit_refused : forall l r,
    low_admits l r = false ->
    low_step l (A_admit r) l
| low_wait_done : forall l d,
    l_code l = 2 ->
    low_step l (A_wait d) l
| low_wait_timeout : forall l d,
    l_code l <> 2 ->
    d = 1 ->
    low_step l (A_wait d) (mkCl 0 (l_poison l) (l_pending l))
| low_wait_keep : forall l d,
    l_code l <> 2 ->
    d <> 1 ->
    low_step l (A_wait d) l
| low_done : forall l e,
    l_code l = 2 ->
    low_step l (A_done e) (mkCl 0 (l_poison l) (l_pending l))
| low_poison : forall l,
    low_step l A_poison (mkCl (l_code l) true (l_pending l)).

(* The Low executable admission agrees with the High predicate. *)
Lemma low_admits_spec : forall l r,
  low_admits l r = true <-> ControlHigh.admits (encode_state l) r.
Proof.
  intros l r.
  unfold low_admits, ControlHigh.admits, encode_state.
  destruct (l_pending l) eqn:Hp; destruct (l_poison l) eqn:Hpo;
  destruct r; destruct (Nat.eqb (l_code l) 0) eqn:Hc;
  destruct (l_code l) eqn:Hcode;
  cbn [m_state m_poisoned m_pending l_code l_poison l_pending];
  rewrite ?Hp, ?Hpo, ?Hc in *; cbn in *.
  all: (intuition (congruence || discriminate || reflexivity)).
Qed.

Theorem low_step_correspondence : forall l a l',
  wf l ->
  low_step l a l' ->
  ControlHigh.step (encode_state l) a (encode_state l').
Proof.
  intros l a l' Hw H; unfold encode_state in *.
  inversion H as
    [ la ra Hadm | la ra Href | ld dd Hcd | ld dd Hcd2 | ld dd Hcd3
    | le ee Hce | lp ].
  - subst; cbn in *.
    apply ControlHigh.step_admit.
    apply low_admits_spec; exact Hadm.
  - (* refused: the High predicate's negation transfers through the spec *)
    subst; cbn in *.
    apply ControlHigh.step_admit_refused.
    intros Hc.
    assert (Hlt : low_admits l' ra = false) by exact Href.
    assert (Hhl : ControlHigh.admits (encode_state l') ra) by exact Hc.
    assert (Hbl : low_admits l' ra = true).
    { apply low_admits_spec; exact Hhl. }
    rewrite Hbl in Hlt; discriminate.
  - apply ControlHigh.step_wait_done; assumption.
  - apply ControlHigh.step_wait_timeout; assumption.
  - apply ControlHigh.step_wait_keep; assumption.
  - apply ControlHigh.step_done; assumption.
  - apply ControlHigh.step_poison.
Qed.

Theorem low_step_preserves_wf : forall l a l',
  wf l -> low_step l a l' -> wf l'.
Proof.
  intros l a l' Hw H; unfold wf in *.
  inversion H; cbn in *; subst; lia.
Qed.

(* Executable encoding for the extraction oracle. Codes:
   admission: 1 = admitted, 0 = refused; wait: 2 = DONE, 3 = timeout,
   4 = keep; done: 5 = writes IDLE; poison: 6 = set. *)
Definition low_step_fn (l : state) (a : ControlHigh.action) : option (state * nat) :=
  match a with
  | A_admit r =>
      if low_admits l r
      then Some (mkCl 1 (l_poison l) false, 1)
      else Some (l, 0)
  | A_wait d =>
      if Nat.eqb (l_code l) 2
      then Some (l, 2)
      else if Nat.eqb d 1
      then Some (mkCl 0 (l_poison l) (l_pending l), 3)
      else Some (l, 4)
  | A_done _ => Some (mkCl 0 (l_poison l) (l_pending l), 5)
  | A_poison => Some (mkCl (l_code l) true (l_pending l), 6)
  end.
