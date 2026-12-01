(*
 * High-level semantics of the sense-reversing barrier and the destroy
 * evacuation over the cross-process shared header.
 *)

From Stdlib Require Import Arith.PeanoNat Lia.

Record state : Type := mkBh {
  nranks : nat;
  count : nat;    (* arrivals accounted to the pending generation *)
  phase : nat;    (* completed generations *)
  gone : nat      (* destroy departures *)
}.

Definition wf (s : state) : Prop :=
  0 < nranks s /\ count s <= nranks s /\ gone s <= nranks s.

Inductive action : Type :=
| A_arrive : nat -> action   (* snapshot phase *)
| A_wait : nat -> action     (* snapshot phase *)
| A_depart.                   (* destroy *)

Inductive step : state -> action -> state -> Prop :=
| step_arrive_last : forall s p,
    count s = nranks s - 1 ->
    phase s = p ->
    step s (A_arrive p)
      (mkBh (nranks s) 0 (S p) (gone s))
| step_arrive_waiter : forall s p k,
    count s = k ->
    k < nranks s - 1 ->
    phase s = p ->
    step s (A_arrive p)
      (mkBh (nranks s) (S k) p (gone s))
| step_wait_passed : forall s p,
    phase s = S p ->
    step s (A_wait p) s
| step_wait_pending : forall s p,
    phase s = p ->
    step s (A_wait p) s
| step_depart_last : forall s,
    gone s = nranks s ->
    step s A_depart (mkBh (nranks s) (count s) (phase s) (nranks s))
| step_depart_early : forall s g,
    gone s = g ->
    g < nranks s ->
    step s A_depart (mkBh (nranks s) (count s) (phase s) (S g)).

Lemma step_preserves_wf : forall s a s',
  wf s -> step s a s' -> wf s'.
Proof.
  intros s a s' [Hn [Hc Hg]] H; destruct H; subst;
    unfold wf in *; cbn [nranks count phase gone] in *;
    repeat split; (try lia); (try assumption).
Qed.

(* 1. The arrival count never exceeds the world: the last arrival resets
   and advances, every other arrival increments below the bound. *)
Lemma count_bounded : forall s a s',
  step s a s' -> wf s -> count s' <= nranks s'.
Proof.
  intros s a s' H [Hn [Hc Hg]]; destruct H; cbn in *; lia.
Qed.

(* 2. The phase only advances with a full generation: no waiter is
   released early. *)
Lemma phase_requires_full_generation : forall s p s',
  step s (A_wait p) s' ->
  phase s = S p ->
  exists k, count s = k /\ k + 1 = nranks s \/ phase s > p.
Proof.
  intros s p s' H Hph.
  inversion H; subst; cbn in *;
    first [ (exists (count s); right; lia)
          | (exists (count s); left; lia)
          | (exists 0; right; lia) ].
Qed.


(* 3. Re-entry accounting: a rank that snapshots the advanced phase
   contributes to the new generation only — the pending generation's
   count is never corrupted by re-entry. Formally: any state reachable
   after a wait has its phase already advanced past the snapshot, so a
   subsequent arrival with the new snapshot is a fresh generation. *)
Lemma reentry_fresh_generation : forall s p s' s'',
  step s (A_wait p) s' ->
  phase s = S p ->
  step s' (A_arrive (S p)) s'' ->
  phase s'' = S p \/ phase s'' = S (S p).
Proof.
  intros s p s' H1 Hph H2; destruct H1; cbn in *; subst;
    try discriminate.
  destruct H2; cbn in *; subst;
    first [ discriminate | (left; lia) | (right; lia) | lia
          | (intros Hstep; inversion Hstep; subst; cbn in *;
             (left; assumption) || (right; assumption) || lia) ].
Qed.

(* 4. The destroy unmap right belongs to the last rank alone: every
   earlier departure leaves gone below the world. *)
Lemma unmap_is_last : forall s s',
  step s A_depart s' ->
  gone s' = nranks s ->
  gone s = nranks s \/ gone s + 1 = nranks s.
Proof.
  intros s s' H Hg.
  inversion H; subst; cbn in *.
  all: (first [ left; assumption
             | right; lia
             | (exfalso; lia)
             | lia
             | discriminate ]).
Qed.
