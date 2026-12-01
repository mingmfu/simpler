(*
 * Low-level encoding of the host_log queue: the flat quadruple the C++
 * slot array and counters hold, the relational step mirroring the
 * verified decisions, and the correspondence into LogHigh.v.
 *)

From Stdlib Require Import Arith.PeanoNat Lia.
From SimplerHostLog Require Import LogHigh.

Record state : Type := mkLl {
  c_capacity : nat;
  c_published : nat;
  c_consumed : nat;
  c_tokens : nat
}.

Definition wf (l : state) : Prop := c_consumed l <= c_published l.

Definition encode_state (l : state) : LogHigh.state :=
  LogHigh.mkLg l.(c_capacity) l.(c_published) l.(c_consumed) l.(c_tokens).

Inductive low_step : state -> LogHigh.action -> state -> Prop :=
| low_publish : forall c p n t,
    p - n < c ->
    low_step (mkLl c p n t) A_publish (mkLl c (S p) n t)
| low_publish_full : forall c p n t,
    p - n >= c ->
    low_step (mkLl c p n t) A_publish (mkLl c p n t)
| low_pop : forall c p n t,
    n < p ->
    low_step (mkLl c p n t) A_pop (mkLl c p (S n) (t - 1))
| low_pop_empty : forall c p n t,
    n >= p ->
    low_step (mkLl c p n t) A_pop (mkLl c p n t)
| low_gap : forall c p n t,
    low_step (mkLl c p n t) A_gap_wait (mkLl c p n (S t))
| low_stop : forall c p n t b,
    n = p ->
    b = true ->
    low_step (mkLl c p n t) (A_stop b) (mkLl c p n t).

Theorem low_step_correspondence : forall l a l',
  low_step l a l' ->
  LogHigh.step (encode_state l) a (encode_state l').
Proof.
  intros l a l' H; unfold encode_state in *.
  inversion H; subst; cbn in *.
  - apply LogHigh.step_publish; (try assumption); lia.
  - apply LogHigh.step_publish_full; (try assumption); lia.
  - apply LogHigh.step_pop; (try assumption); lia.
  - apply LogHigh.step_pop_empty; (try assumption); lia.
  - apply LogHigh.step_gap_wait.
  - apply LogHigh.step_stop; (try assumption); lia.
Qed.

Theorem low_step_preserves_wf : forall l a l',
  wf l -> low_step l a l' -> wf l'.
Proof.
  intros l a l' Hw H; unfold wf, encode_state in *.
  inversion H; subst; cbn in *; lia.
Qed.

(* Executable encoding for the extraction oracle. Codes:
   1 = published, 2 = refused-full, 3 = popped, 4 = pop-empty,
   5 = gap-token, 6 = stop. *)
Definition low_step_fn (l : state) (a : LogHigh.action) : option (state * nat) :=
  match a with
  | A_publish =>
      if Nat.ltb (l.(c_published) - l.(c_consumed)) l.(c_capacity)
      then Some (mkLl l.(c_capacity) (S l.(c_published)) l.(c_consumed) l.(c_tokens), 1)
      else Some (l, 2)
  | A_pop =>
      if Nat.ltb l.(c_consumed) l.(c_published)
      then Some (mkLl l.(c_capacity) l.(c_published) (S l.(c_consumed)) (l.(c_tokens) - 1), 3)
      else Some (l, 4)
  | A_gap_wait =>
      Some (mkLl l.(c_capacity) l.(c_published) l.(c_consumed) (S l.(c_tokens)), 5)
  | A_stop _ => Some (l, 6)
  end.
