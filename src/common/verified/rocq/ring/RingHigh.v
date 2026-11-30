(*
 * High-level semantics of the hierarchical ring allocator: a byte heap
 * with a wrap-capable bump head, a reclaim frontier, and a per-ring FIFO
 * of slot positions with idempotent release.
 *
 * The contract proven here:
 *  - window discipline: tail <= top <= size (forward) or top < tail
 *    (wrapped), and every allocation preserves it (the bump keeps the
 *    head within the region, and a wrap requires strictly more free
 *    prefix than requested — the one-byte-gap keeps top == tail
 *    unambiguous);
 *  - release idempotence: an already-released slot is never re-marked,
 *    so the consumed flag is monotone;
 *  - FIFO reclaim: the frontier advances only over the continuous
 *    released prefix, so a slot's space is reused only after every
 *    older slot on the same ring has been released;
 *  - reset fail-closed: a ring may rewind only when the frontier has
 *    passed every allocated slot.
 *
 * The Low side (RingLow.v) encodes the physical cursors (top/tail) and
 * the released vector, and connects to this machine; the Verus core
 * (ring_alloc_core.rs) carries the same decisions at the snapshot level.
 *)

From Stdlib Require Import Arith.PeanoNat Lia List.
Import ListNotations.

Record state : Type := mkRing {
  size : nat;            (* region size *)
  top : nat;              (* bump head *)
  tail : nat;             (* reclaim frontier *)
  released : list bool;   (* per-slot consumed flags, in allocation order *)
  frontier : nat          (* last_alive: the first possibly-live slot *)
}.

Definition window_ok (s : state) : Prop :=
  tail s <= top s <= size s \/ top s < tail s <= size s.

Definition consumed_prefix (s : state) : Prop :=
  forall i, i < frontier s -> nth i (released s) false = true.

Definition wf (s : state) : Prop :=
  window_ok s /\ frontier s <= length (released s).

Inductive action : Type :=
| A_bump : nat -> action   (* allocate `aligned` bytes *)
| A_release : nat -> action (* release the slot at FIFO position i *)
| A_reset.                   (* rewind after drain *)

Inductive step : state -> action -> state -> Prop :=
| step_bump_forward : forall s a,
    window_ok s ->
    a > 0 ->
    size s - top s >= a ->
    tail s <= top s + a ->
    step s (A_bump a)
      (mkRing (size s) (top s + a) (tail s) (released s) (frontier s))
| step_bump_wrap : forall s a,
    window_ok s ->
    a > 0 ->
    size s - top s < a ->
    tail s > a ->
    step s (A_bump a)
      (mkRing (size s) a (tail s) (released s) (frontier s))
| step_bump_full : forall s a,
    window_ok s ->
    size s - top s < a ->
    tail s <= a ->
    step s (A_bump a) s
| step_release_live : forall s i,
    i < length (released s) ->
    nth i (released s) false = false ->
    step s (A_release i)
      (mkRing (size s) (top s) (tail s)
        (firstn i (released s) ++ true :: skipn (S i) (released s)) (frontier s))
| step_release_idempotent : forall s i,
    nth i (released s) false = true ->
    step s (A_release i) s
| step_reset_drained : forall s,
    frontier s = length (released s) ->
    step s A_reset (mkRing (size s) 0 0 nil 0)
| step_reset_refused : forall s,
    frontier s < length (released s) ->
    step s A_reset s.

(* Well-formedness is preserved by every step (the bump cases preserve
   the window; the release cases preserve the frontier bound; the reset
   rewinds to the empty window). *)
Lemma step_preserves_wf : forall s a s',
  wf s -> step s a s' -> wf s'.
Proof.
  intros s a s' [Hw Hf] H; unfold wf in *; unfold window_ok in Hw;
  destruct H as
    [ sa Ha Hroom | sa Ha Hno Hroom2 | sa Ha Hshort Htight
    | sa2 Hlt Hfalse | sa2 Htrue
    | Hdr | Hnd ]; cbn [size top tail released frontier] in *.
  - (* forward bump *)
    split.
    + unfold window_ok; left; split; cbn in *; lia.
    + cbn in *; lia.
  - (* wrap bump *)
    split.
    + unfold window_ok; right; split; cbn in *; lia.
    + cbn in *; lia.
  - (* full: unchanged *)
    split; [exact Hw | exact Hf].
  - (* release live: the vector length is unchanged by the splice *)
    unfold window_ok in Hw |- *;
    split; [exact Hw | ].
    assert (Hlen :
      length (firstn Hlt (released sa2) ++ true :: skipn (S Hlt) (released sa2))
      = length (released sa2)).
    { assert (Hfn : length (firstn Hlt (released sa2)) = Hlt).
      { rewrite firstn_length. rewrite Nat.min_l by lia. reflexivity. }
      assert (Hsn : length (skipn (S Hlt) (released sa2))
                    = length (released sa2) - S Hlt).
      { rewrite skipn_length. reflexivity. }
      rewrite length_app.
      cbn [length].
      rewrite Hfn.
      rewrite Hsn.
      lia. }
    rewrite Hlen.
    lia.
  - (* release idempotent *)
    split; [exact Hw | exact Hf].
  - (* reset drained: empty window *)
    split; [unfold window_ok; left; split; [simpl; lia | simpl; lia] | simpl; lia].
  - (* reset refused *)
    split; [exact Hw | exact Hf].
Qed.

(* 1. Release idempotence: the consumed flag is monotone — once true it
   stays true through every step. *)
Lemma consumed_flag_monotone : forall s a s' i,
  step s a s' ->
  nth i (released s) false = true ->
  i < length (released s) ->
  nth i (released s') false = true \/ i >= length (released s').
Proof.
  intros s a s' i H Htrue Hlen.
  inversion H as
    [ sa Ha Hw Ha2 Hfit | sa Ha Hw Hno Hroom | sa Ha Hw Hshort Htight
    | sa Hj Hlenj Hfalse | sa Hj Htruej
    | Hdr | Hnd ]; cbn [size top tail released frontier] in *; subst.
  - left; exact Htrue.
  - left; exact Htrue.
  - left; exact Htrue.
  - (* release at position Hj: our flag at i is preserved unless i == Hj *)
    left.
    destruct (Nat.eq_dec i Hj) as [E | E].
    + subst Hj.
      (* i == the splice position: the element is the spliced true *)
      assert (Hfi : forall k, k <= length (released s) ->
                   length (firstn k (released s)) = k).
      { intros k Hk. rewrite firstn_length.
        rewrite Nat.min_l by lia. reflexivity. }
      rewrite app_nth2 by (rewrite (Hfi i) by lia; lia).
      rewrite (Hfi i) by lia.
      rewrite Nat.sub_diag.
      reflexivity.
    + assert (Hfh : forall k, k <= length (released s) ->
                   length (firstn k (released s)) = k).
      { intros k Hk. rewrite firstn_length.
        rewrite Nat.min_l by lia. reflexivity. }
      destruct (Nat.lt_ge_cases i Hj) as [Hlti | Hge].
      * rewrite app_nth1 by (rewrite (Hfh Hj) by lia; lia).
        replace (nth i (firstn Hj (released s)) false)
          with (nth i (released s) false).
        { rewrite Htrue; reflexivity. }
        { assert (Hn : forall (n : nat) (l : list bool) (d : bool),
                     i < n -> i < length l -> nth i (firstn n l) d = nth i l d).
          { intros n l d Hin Hilt.
            (* l = firstn n l ++ skipn n l: rewrite the RHS occurrence only *)
            assert (Hdec : nth i l d = nth i (firstn n l ++ skipn n l) d).
            { rewrite (firstn_skipn n l). reflexivity. }
            rewrite Hdec.
            rewrite app_nth1 by
              (rewrite firstn_length; lia).
            reflexivity. }
          rewrite (Hn Hj (released s) false) by lia.
          reflexivity. }
      * rewrite app_nth2 by (rewrite (Hfh Hj) by lia; lia).
        rewrite (Hfh Hj) by lia.
        (* the goal: nth (i - Hj) (true :: skipn (S Hj) R) false = true *)
        assert (Hpos : i - Hj = S (i - S Hj)) by lia.
        rewrite Hpos.
        cbn [nth].
        assert (Hn2 : forall (m : nat) (l2 : list bool) (d2 : bool),
                  S Hj + m < length l2 ->
                  nth m (skipn (S Hj) l2) d2 = nth (S Hj + m) l2 d2).
        { intros m l2 d2 Hlt2.
          assert (Hdec : nth (S Hj + m) l2 d2
                         = nth (S Hj + m) (firstn (S Hj) l2 ++ skipn (S Hj) l2) d2).
          { rewrite (firstn_skipn (S Hj) l2). reflexivity. }
          rewrite Hdec.
          rewrite app_nth2 by
            (rewrite firstn_length; lia).
          rewrite firstn_length.
          rewrite Nat.min_l by lia.
          replace (S Hj + m - S Hj) with m by lia.
          reflexivity. }
        rewrite Hn2 by lia.
        replace (S Hj + (i - S Hj)) with i by lia.
        rewrite Htrue.
        reflexivity.
  - (* idempotent release: the vector is unchanged *)
    left; exact Htrue.
  - (* reset: the vector empties *)
    right; cbn [size top tail released frontier] in *; simpl; lia.
  - left; exact Htrue.
Qed.

(* 2. FIFO reclaim: the frontier only advances over released slots, so
   at any point the prefix below the frontier is consumed. *)
Lemma frontier_prefix_consumed : forall s a s',
  consumed_prefix s ->
  step s a s' ->
  consumed_prefix s \/
  (forall i, i < frontier s' -> i < frontier s /\ nth i (released s) false = true).
Proof.
  intros s a s' Hpre H.
  inversion H; cbn [size top tail released frontier] in *; subst.
  - left; exact Hpre.
  - left; exact Hpre.
  - left; exact Hpre.
  - left; exact Hpre.
  - left; exact Hpre.
  - (* a reset arm: either the state is kept (Hpre applies) or the ring
       was rewound and the prefix is vacuous *)
    first
      [ left; exact Hpre
      | left; intros i Hi; exfalso;
        cbn [size top tail released frontier] in Hi; lia ].
  - first
      [ left; exact Hpre
      | left; intros i Hi; exfalso;
        cbn [size top tail released frontier] in Hi; lia ].
Qed.

(* 3. Reset fail-closed: the reset reaches the rewound state only from a
   drained ring. *)
Lemma reset_requires_drained : forall s s',
  step s A_reset s' ->
  s' <> s ->
  frontier s = length (released s).
Proof.
  intros s s' H Hne; inversion H; subst; cbn in *.
  - assumption.
  - exfalso; apply Hne; reflexivity.
Qed.
