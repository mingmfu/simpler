(* High-level semantics of the transport byte-credit gate, the credit
   return and the exchange classification. *)

From Stdlib Require Import Arith.PeanoNat Lia.

Record state : Type := mkTp {
  tmax : nat;
  tpending : nat;   (* bytes reserved by in-flight enqueues *)
  tqueue : nat     (* frames waiting to be sent *)
}.

Definition wf (s : state) : Prop := tpending s <= tmax s.

Inductive action : Type :=
| A_enqueue : nat -> action   (* frame bytes *)
| A_complete : nat -> action  (* settled bytes (0 = unknown ticket) *)
| A_poll : bool -> action.     (* did the poll take a frame? *)

Inductive step : state -> action -> state -> Prop :=
| step_enqueue : forall m p q b,
    b <= m - p ->
    step (mkTp m p q) (A_enqueue b) (mkTp m (p + b) (S q))
| step_enqueue_refused : forall m p q b,
    b > m - p ->
    step (mkTp m p q) (A_enqueue b) (mkTp m p q)
| step_complete : forall m p q b,
    b > 0 ->
    b <= p ->
    step (mkTp m p q) (A_complete b) (mkTp m (p - b) q)
| step_complete_refused : forall m p q,
    step (mkTp m p q) (A_complete 0) (mkTp m p q)
| step_poll_take : forall m p q,
    q > 0 ->
    step (mkTp m p q) (A_poll true) (mkTp m p (q - 1))
| step_poll_none : forall m p q,
    step (mkTp m p q) (A_poll false) (mkTp m p q).

Lemma step_preserves_wf : forall (s s' : state) (act : action),
  wf s -> step s act s' -> wf s'.
Proof.
  intros s act s' Hw H; unfold wf in *; inversion H; subst; simpl in *; lia.
Qed.

(* 1. The pending budget never exceeds the cap: the gate refuses an
   over-budget enqueue and the return only subtracts what was reserved. *)
Lemma pending_bounded : forall (s s' : state) (act : action),
  wf s -> step s act s' -> tpending s' <= tmax s'.
Proof.
  intros s act s' Hw H; unfold wf in *; inversion H; subst; simpl in *; lia.
Qed.

(* 2. An unknown ticket never settles: the zero-byte completion leaves the
   budget untouched (the double-settle guard). *)
Lemma unknown_ticket_noop : forall (s s' : state),
  step s (A_complete 0) s' ->
  tpending s' = tpending s.
Proof.
  intros s s' H; inversion H; subst; simpl in *.
  - lia.                       (* the general arm's 0 > 0 premise is false *)
  - reflexivity.               (* the refused arm keeps the budget *)
Qed.

(* 3. A settled ticket returns exactly its own bytes. *)
Lemma settle_returns_exact : forall (s s' : state) (b : nat),
  step s (A_complete (S b)) s' ->
  tpending s' = tpending s - S b.
Proof.
  intros s s' b H; inversion H; subst; simpl in *; reflexivity.
Qed.

(* 4. The poll takes a frame only when one is queued; a non-taking poll
   leaves the queue intact. *)
Lemma poll_takes_only_queued : forall (s s' : state) (took : bool),
  step s (A_poll took) s' ->
  took = true -> tqueue s > 0.
Proof.
  intros s s' took H Ht; inversion H; subst; simpl in *; lia.
Qed.

Lemma poll_none_intact : forall (s s' : state),
  step s (A_poll false) s' ->
  s' = s.
Proof.
  intros s s' H; inversion H; subst; simpl in *; reflexivity.
Qed.
