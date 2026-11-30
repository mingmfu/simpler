From Stdlib Require Import NArith Bool Lia.
From SimplerDevicePredicate Require Import High.
Open Scope N_scope.
Definition addr op declared width base start off extent :=
  if (1 <=? op) && (op <=? 6) && width_ok width && (declared =? width) &&
    (off <? extent) && (base + (start + off) * width + (width-1) <=? max64)
  then Some (base + (start + off) * width) else None.
Theorem correspondence : forall op d w b s o e a,
  addr op d w b s o e = Some a <-> valid op d w b s o e /\ a = b + (s+o)*w.
Proof.
  intros. unfold addr, valid.
  destruct (_ && _) eqn:H.
  - repeat rewrite Bool.andb_true_iff in H.
    repeat rewrite N.leb_le in H. rewrite N.eqb_eq, N.ltb_lt in H.
    split; intros; [inversion H0; intuition | destruct H0 as [_ ->]; reflexivity].
  - split; [discriminate|]. intros [[Hop [Hw [Hd [Ho Hlast]]]] _].
    assert (((1 <=? op) && (op <=? 6) && width_ok w && (d =? w) &&
       (o <? e) && (b+(s+o)*w+(w-1) <=? max64)) = true).
    { repeat rewrite Bool.andb_true_iff. repeat rewrite N.leb_le.
      rewrite N.eqb_eq, N.ltb_lt. tauto. }
    congruence.
Qed.
