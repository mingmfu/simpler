(*
 * High-level semantics of the AICoreCompletionMailbox MPSC ring.
 *
 * Abstract model: tickets 0, 1, 2, ... in a single FIFO order. Producers
 * claim consecutive tickets (the CAS on head), publish each ticket exactly
 * once, and the single consumer drains in ticket order; a pop is ready
 * only when the next ticket is published, so a gap (a claimed but not yet
 * published ticket) stalls the drain instead of reordering it. The FIFO
 * order is carried by the ticket identities themselves — drained ticket j
 * is ticket j — so the contract below is the conjunction of:
 *
 *  - monotonicity: tail <= head at all times;
 *  - capacity: the in-flight window head - tail never exceeds the ring
 *    capacity — the slot-reuse safety bound;
 *  - publication gating: a pop is Ready exactly when the next ticket is
 *    published; Empty and Gap never advance the cursor;
 *  - exactly-once: publication flips a ticket's flag at most once, and a
 *    Ready pop advances the drain by exactly one.
 *
 * The Low side (MailboxLow.v) encodes the physical publication as the seq
 * gate (seq = ticket + 1, each slot's seq written once per round) and
 * connects to this machine; the Verus core (completion_mailbox_core.rs)
 * carries the same decisions at the snapshot level.
 *)

From Stdlib Require Import Arith.PeanoNat Lia.

Record state : Type := mkState {
  cap       : nat;
  head      : nat;              (* tickets claimed, in order *)
  tail      : nat;               (* tickets drained, in order *)
  published : nat -> bool       (* per-ticket publication flag *)
}.

Definition wf (s : state) : Prop :=
  s.(tail) <= s.(head) /\ s.(head) - s.(tail) <= s.(cap).

Definition update (f : nat -> bool) (i : nat) : nat -> bool :=
  fun j => if Nat.eqb j i then true else f j.

(* Two states differing in the head field are distinct. *)
Lemma head_field_distinct : forall c h1 t p h2,
  h1 <> h2 -> mkState c h1 t p <> mkState c h2 t p.
Proof.
  intros c h1 t p h2 Hne Heq.
  apply (f_equal head) in Heq; simpl in Heq; apply Hne; exact Heq.
Qed.

(* Two states differing in the tail field are distinct. *)
Lemma tail_field_distinct : forall c h t1 p t2,
  t1 <> t2 -> mkState c h t1 p <> mkState c h t2 p.
Proof.
  intros c h t1 p t2 Hne Heq.
  apply (f_equal tail) in Heq; simpl in Heq; apply Hne; exact Heq.
Qed.

Inductive action : Type :=
| A_claim : action          (* producer claims the next ticket *)
| A_publish : nat -> action (* the claimant of that ticket publishes it *)
| A_pop.                      (* the consumer decides a pop *)

Inductive step : state -> action -> state -> Prop :=
| step_claim : forall s,
    s.(head) - s.(tail) < s.(cap) ->
    step s A_claim (mkState s.(cap) (S s.(head)) s.(tail) s.(published))
| step_claim_full : forall s,
    s.(head) - s.(tail) >= s.(cap) ->
    step s A_claim s
| step_publish : forall s i,
    i < s.(head) ->
    s.(published) i = false ->
    step s (A_publish i)
      (mkState s.(cap) s.(head) s.(tail) (update s.(published) i))
| step_publish_twice : forall s i,
    s.(published) i = true ->
    step s (A_publish i) s
| step_pop_ready : forall s,
    s.(tail) < s.(head) ->
    s.(published) s.(tail) = true ->
    step s A_pop (mkState s.(cap) s.(head) (S s.(tail)) s.(published))
| step_pop_empty : forall s,
    s.(tail) >= s.(head) ->
    step s A_pop s
| step_pop_gap : forall s,
    s.(tail) < s.(head) ->
    s.(published) s.(tail) = false ->
    step s A_pop s.

Definition success (s : state) (a : action) (s' : state) : Prop :=
  step s a s' /\ s' <> s.

(* Well-formedness is preserved by every step. *)
Lemma step_preserves_wf : forall s a s',
  wf s -> step s a s' -> wf s'.
Proof.
  intros s a s' Hw Hstep; destruct Hw as [Hle Hcap]; destruct Hstep.
  - (* claim: bridge S head - tail *)
    unfold wf; cbn [cap head tail published].
    assert (Hb : S (head s) - tail s = S (head s - tail s)) by (apply Nat.sub_succ_l; lia).
    split; [lia | lia].
  - (* full *)
    unfold wf; cbn [cap head tail published]; split; [assumption | assumption].
  - (* publish *)
    unfold wf; cbn [cap head tail published]; split; [assumption | assumption].
  - (* double publish *)
    unfold wf; cbn [cap head tail published]; split; [assumption | assumption].
  - (* pop ready: bridge head - S tail *)
    unfold wf; cbn [cap head tail published].
    assert (Hb : head s - S (tail s) = pred (head s - tail s)) by (apply Nat.sub_succ_r).
    split; [lia | lia].
  - (* empty *)
    unfold wf; cbn [cap head tail published]; split; [assumption | assumption].
  - (* gap *)
    unfold wf; cbn [cap head tail published]; split; [assumption | assumption].
Qed.

(* 1. Monotonicity: tail <= head, preserved from a well-formed state. *)
Lemma tail_le_head : forall s a s',
  wf s -> step s a s' -> s'.(tail) <= s'.(head).
Proof.
  intros s a s' Hw H; destruct Hw as [Hle Hcap]; destruct H;
  cbn [cap head tail published]; try assumption; lia.
Qed.

(* 2. Capacity: a claim succeeds exactly within the capacity window. *)
Lemma claim_success_iff : forall s s',
  success s A_claim s' <->
  (s.(head) - s.(tail) < s.(cap) /\
   s' = mkState s.(cap) (S s.(head)) s.(tail) s.(published)).
Proof.
  intros s s'; unfold success; split.
  - intros [Hst Hne]; inversion Hst; subst.
    + repeat split; try assumption; reflexivity.
    + exfalso; apply Hne; reflexivity.
  - intros [H1 H2]; subst s'; split.
    + apply step_claim; assumption.
    + intro Heq; apply (f_equal head) in Heq; simpl in Heq; lia.
Qed.

(* 3. Publication happens exactly once per ticket. *)
Lemma publish_exactly_once : forall s i s',
  step s (A_publish i) s' -> s'.(published) i = true.
Proof.
  intros s i s' H; inversion H; subst.
  - unfold update; simpl; rewrite Nat.eqb_refl; reflexivity.
  - assumption.
Qed.

Lemma publish_twice_preserves : forall s i,
  s.(published) i = true ->
  step s (A_publish i) s.
Proof.
  intros s i H; apply step_publish_twice; assumption.
Qed.

(* 4. A Ready pop advances the drain by exactly one; Empty and Gap never
   advance it. *)
Lemma pop_ready_iff : forall s s',
  success s A_pop s' <->
  (s.(tail) < s.(head) /\ s.(published) s.(tail) = true
   /\ s' = mkState s.(cap) s.(head) (S s.(tail)) s.(published)).
Proof.
  intros s s'; unfold success; split.
  - intros [Hst Hne]; inversion Hst; subst.
    + repeat split; try assumption; reflexivity.
    + exfalso; apply Hne; reflexivity.
    + exfalso; apply Hne; reflexivity.
  - intros [H1 [H2 H3]]; subst s'; split.
    + apply step_pop_ready; assumption.
    + intro Heq; apply (f_equal tail) in Heq; simpl in Heq; lia.
Qed.

Lemma pop_refused_preserves : forall s s',
  step s A_pop s' -> s' = s \/ s'.(tail) = S s.(tail).
Proof.
  intros s s' H; inversion H; subst; [right; reflexivity | left; reflexivity | left; reflexivity].
Qed.

(* 5. The publication gate: a Ready pop requires the next ticket published,
   and publishing sets that flag at its own ticket only. *)
Lemma pop_ready_requires_published : forall s s',
  success s A_pop s' -> s.(published) s.(tail) = true.
Proof.
  intros s s' H; apply pop_ready_iff in H; tauto.
Qed.

Lemma update_pointwise : forall f i j,
  j <> i -> update f i j = f j.
Proof.
  intros f i j Hne; unfold update; simpl.
  destruct (Nat.eqb_spec j i) as [E | E]; [exfalso; apply Hne; exact E | reflexivity].
Qed.

Lemma update_at : forall f i,
  update f i i = true.
Proof.
  intros f i; unfold update; simpl; rewrite Nat.eqb_refl; reflexivity.
Qed.
