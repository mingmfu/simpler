From Stdlib Require Import NArith Bool Lia.
Open Scope N_scope.
Definition max64 : N := 2^64 - 1.
Definition width_ok w := (w =? 1) || (w =? 2) || (w =? 4) || (w =? 8).
Definition valid op declared width base start off extent :=
  (1 <= op <= 6) /\ width_ok width = true /\ declared = width /\ off < extent /\
  base + (start + off) * width + (width-1) <= max64.
