(*
 * Low-level encoding of the ring allocator: the physical cursors
 * (top/tail) and the released vector exactly as the C++ HeapRing stores
 * them, plus the correspondence into RingHigh.v.
 *)

From Stdlib Require Import Arith.PeanoNat Lia List.
Import ListNotations.
From SimplerRingAlloc Require Import RingHigh.

Record state : Type := mkRl {
  l_size : nat;
  l_top : nat;
  l_tail : nat;
  l_released : list bool;
  l_frontier : nat
}.

Definition wf (l : state) : Prop :=
  RingHigh.window_ok (mkRing l.(l_size) l.(l_top) l.(l_tail) l.(l_released) l.(l_frontier))
  /\ l.(l_frontier) <= length l.(l_released).

Definition encode_state (l : state) : RingHigh.state :=
  mkRing l.(l_size) l.(l_top) l.(l_tail) l.(l_released) l.(l_frontier).

Inductive low_step : state -> action -> state -> Prop :=
| low_bump_forward : forall l a,
    a > 0 ->
    l_size l - l_top l >= a ->
    l_tail l <= l_top l + a ->
    low_step l (A_bump a)
      (mkRl (l_size l) (l_top l + a) (l_tail l) (l_released l) (l_frontier l))
| low_bump_wrap : forall l a,
    a > 0 ->
    l_size l - l_top l < a ->
    l_tail l > a ->
    low_step l (A_bump a)
      (mkRl (l_size l) a (l_tail l) (l_released l) (l_frontier l))
| low_bump_full : forall l a,
    l_size l - l_top l < a ->
    l_tail l <= a ->
    low_step l (A_bump a) l
| low_release : forall l i,
    i < length (l_released l) ->
    nth i (l_released l) false = false ->
    low_step l (A_release i)
      (mkRl (l_size l) (l_top l) (l_tail l)
        (firstn i (l_released l) ++ true :: skipn (S i) (l_released l))
        (l_frontier l))
| low_release_idem : forall l i,
    nth i (l_released l) false = true ->
    low_step l (A_release i) l
| low_reset_drained : forall l,
    l_frontier l = length (l_released l) ->
    low_step l A_reset (mkRl (l_size l) 0 0 nil 0)
| low_reset_refused : forall l,
    l_frontier l < length (l_released l) ->
    low_step l A_reset l.

Theorem low_step_correspondence : forall l a l',
  wf l ->
  low_step l a l' ->
  RingHigh.step (encode_state l) a (encode_state l').
Proof.
  intros l a l' [Hw _] H; unfold encode_state, wf in *.
  unfold RingHigh.window_ok in Hw.
  inversion H; cbn in *; subst.
  - apply RingHigh.step_bump_forward.
    + exact Hw.
    + assumption.
    + cbn [RingHigh.size RingHigh.top]; lia.
    + assumption.
  - apply RingHigh.step_bump_wrap.
    + exact Hw.
    + assumption.
    + cbn [RingHigh.size RingHigh.top]; lia.
    + assumption.
  - apply RingHigh.step_bump_full.
    + exact Hw.
    + assumption.
    + assumption.
  - apply RingHigh.step_release_live; assumption.
  - apply RingHigh.step_release_idempotent; assumption.
  - apply RingHigh.step_reset_drained; assumption.
  - apply RingHigh.step_reset_refused; assumption.
Qed.

Theorem low_step_preserves_wf : forall l a l',
  wf l -> low_step l a l' -> wf l'.
Proof.
  intros l a l' [Hw Hf] H; unfold wf in *; unfold encode_state in *.
  unfold RingHigh.window_ok in Hw.
  inversion H; cbn [l_size l_top l_tail l_released l_frontier
                    RingHigh.size RingHigh.top RingHigh.tail
                    RingHigh.released RingHigh.frontier] in *; subst.
  - split.
    + unfold RingHigh.window_ok; left;
      cbn [RingHigh.tail RingHigh.top RingHigh.size]; lia.
    + cbn [RingHigh.frontier]; lia.
  - split.
    + unfold RingHigh.window_ok; right;
      cbn [RingHigh.tail RingHigh.top RingHigh.size]; lia.
    + cbn [RingHigh.frontier]; lia.
  - split; [exact Hw | exact Hf].
  - split; [exact Hw | ].
    assert (Hlen :
      length (firstn i (l_released l) ++ true :: skipn (S i) (l_released l))
      = length (l_released l)).
    { assert (Hfh : forall k, k <= length (l_released l) ->
                   length (firstn k (l_released l)) = k).
      { intros k Hk. rewrite firstn_length.
        rewrite Nat.min_l by lia. reflexivity. }
      rewrite length_app.
      cbn [length].
      rewrite (Hfh i) by lia.
      assert (Hsn : length (skipn (S i) (l_released l))
                    = length (l_released l) - S i).
      { rewrite skipn_length. reflexivity. }
      lia. }
    rewrite Hlen; lia.
  - split; [exact Hw | exact Hf].
  - split; [unfold RingHigh.window_ok; left; simpl; lia | simpl; lia].
  - split; [exact Hw | exact Hf].
Qed.

(* Executable encoding for the extraction oracle. Codes:
   0 = refused/full, 1 = forward, 2 = wrap; release: 3 = consumed,
   4 = idempotent no-op; reset: 5 = rewound, 6 = refused. *)
Definition low_step_fn (l : state) (a : action) : option (state * nat) :=
  match a with
  | A_bump b =>
      if Nat.leb b 0
      then Some (l, 0)
      else if Nat.leb (l_size l - l_top l) b
      then (if Nat.ltb b (l_tail l)
            then Some (mkRl (l_size l) b (l_tail l) (l_released l) (l_frontier l), 2)
            else Some (l, 0))
      else Some (mkRl (l_size l) (l_top l + b) (l_tail l) (l_released l) (l_frontier l), 1)
  | A_release i =>
      if Nat.ltb i (length (l_released l))
      then match nth i (l_released l) false with
           | false => Some (mkRl (l_size l) (l_top l) (l_tail l)
                         (firstn i (l_released l) ++ true :: skipn (S i) (l_released l))
                         (l_frontier l), 3)
           | true => Some (l, 4)
           end
      else Some (l, 4)
  | A_reset =>
      if Nat.eqb (l_frontier l) (length (l_released l))
      then Some (mkRl (l_size l) 0 0 nil 0, 5)
      else Some (l, 6)
  end.
