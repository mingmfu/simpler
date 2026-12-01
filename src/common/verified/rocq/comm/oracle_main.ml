(* OCaml driver for the extracted barrier/evacuation decision oracle
 * (comm_low.ml, extracted from CommLow.low_step_fn).
 *
 * Input protocol on stdin, one action per line:
 *   init N          a barrier over N ranks, no arrivals
 *   arrive          one rank arrives (prints the phase-snapshot decision)
 *   wait P          one rank polls for the phase past snapshot P
 *   depart          one rank leaves the destroy protocol
 * Output: "code:count:phase:gone" with codes:
 *   arrival 1 = last / 0 = waiter; wait 0 = passed / 1 = timeout;
 *   depart 0 = last (unmap+unlink) / 1 = early (wait drained). *)

let invalid message =
  prerr_endline ("comm oracle: " ^ message);
  exit 3

let () =
  let open Comm_low in
  let nranks = ref 4 in
  let s = ref { l_nranks = 4; l_count = 0; l_phase = 0; l_gone = 0 } in
  let show r st =
    Printf.printf "%d:%d:%d:%d\n%!" r st.l_count st.l_phase st.l_gone
  in
  try
    while true do
      let line = input_line stdin in
      match String.split_on_char ' ' (String.trim line) with
      | [ "init"; n ] ->
          nranks := int_of_string n;
          s := { l_nranks = !nranks; l_count = 0; l_phase = 0; l_gone = 0 };
          show 0 !s
      | [ "arrive" ] ->
          (match low_step_fn !s (A_arrive !s.l_phase) with
           | Some (s', code) -> s := s'; show code s'
           | None -> invalid "violated precondition")
      | [ "wait"; p ] ->
          let p = int_of_string p in
          (match low_step_fn !s (A_wait p) with
           | Some (s', code) -> s := s'; show code s'
           | None -> invalid "violated precondition")
      | [ "depart" ] ->
          (match low_step_fn !s A_depart with
           | Some (s', code) -> s := s'; show code s'
           | None -> invalid "violated precondition")
      | _ -> invalid "expected init N | arrive | wait P | depart"
    done
  with End_of_file -> ()
