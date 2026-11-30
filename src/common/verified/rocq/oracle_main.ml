(* OCaml driver for the extracted completion-gate oracle
 * (completion_gate_low.ml, extracted from Low.low_step_fn).
 *
 * Input protocol on stdin, one action per line:
 *   create:N      initialize with N participants, prints the initial state
 *   arrive        register an arrival
 *   elect         attempt the last-arrival marker CAS
 *   publish       attempt publication
 *   claim         attempt the cleanup claim
 * The oracle prints, after each action, the observation
 * "counter:byte:code" of the successor state. Observation codes:
 *   0 arrival registered, 1 elect won, 2 elect refused,
 *   3 published, 4 publish refused, 5 claimed, 6 claim refused. *)

let invalid message =
  prerr_endline ("completion-gate oracle: " ^ message);
  exit 3

let state =
  ref { Completion_gate_low.l_participants = 0; l_counter = 0; l_byte = 0 }

let () =
  try
    while true do
      let line = input_line stdin in
      let next =
        match String.split_on_char ':' (String.trim line) with
        | [ "create"; n ] ->
            let participants = int_of_string n in
            state := { Completion_gate_low.l_participants = participants; l_counter = 0;
                       l_byte = 0 };
            ({ Completion_gate_low.l_participants = participants; l_counter = 0;
                 l_byte = 0 }, ~-1)
        | [ "arrive" ] -> Completion_gate_low.low_step_fn !state Completion_gate_low.A_arrive
        | [ "elect" ] -> Completion_gate_low.low_step_fn !state Completion_gate_low.A_elect
        | [ "publish" ] -> Completion_gate_low.low_step_fn !state Completion_gate_low.A_publish
        | [ "claim" ] -> Completion_gate_low.low_step_fn !state Completion_gate_low.A_claim
        | _ -> invalid "expected create:N | arrive | elect | publish | claim"
      in
      let (s', code) = next in
      state := s';
      Printf.printf "%d:%d:%d:%d\n%!" s'.Completion_gate_low.l_counter s'.Completion_gate_low.l_byte code
        (if code = ~-1 then 0 else code)
    done
  with End_of_file -> ()
