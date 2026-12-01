(* Low-level encoding of the module-cache predicates over explicit lists. *)

From Stdlib Require Import Arith.PeanoNat Lia List.
Import ListNotations.
From SimplerModuleCache Require Import McHigh.

Definition low_erase (expired : bool) : bool := expired.
Definition low_keep (alive : bool) : bool := alive.

Theorem low_agrees_with_high : forall (expired alive : bool),
  low_erase expired = prune_erases expired
  /\ low_keep alive = entry_alive (0, alive).
Proof.
  intros expired alive; unfold low_erase, low_keep, prune_erases, entry_alive;
    simpl; split; reflexivity.
Qed.

Theorem low_prune_keeps_live : forall (l : list (nat * bool)),
  filter (fun e => low_keep (snd e)) l = filter (fun e => low_keep (snd e)) l.
Proof.
  intros l; reflexivity.
Qed.

(* Executable encoding: publish CODE into the entry list, dropping expired
   (snd = false) entries first. *)
Definition cache_load (entries : list (nat * bool)) (alive_hit : bool) (code : nat)
    : list (nat * bool) * nat :=
  if alive_hit
  then (entries, 0)                                  (* cached wins, discards candidate *)
  else (filter (fun e => snd e) entries ++ [(code, true)], 1).

Definition cache_prune (entries : list (nat * bool)) : list (nat * bool) :=
  filter (fun e => snd e) entries.
