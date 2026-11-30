(* OCaml driver for the extracted group-rendezvous decision oracle
 * (group_low.ml, extracted from GroupLow.low_step_fn).
 *
 * Input protocol on stdin, one action per line:
 *   init           open a fresh batch (active, all counters zero)
 *   register       a rank registers its frame
 *   deposit        the leader deposits replies
 *   withdraw       a timed-out waiter without a leader withdraws
 *   depart         a waiter departs (or the last departure resets)
 * Output after each action: "active:arrived:departed:leader:done:code"
 * with codes: 0 publish/noop, 1 registered, 2 registered-and-leader,
 * 3 refused full, 4 deposited, 5 withdrew, 6 departed, 7 reset, 8 noop. *)

let invalid message =
  prerr_endline ("group oracle: " ^ message);
  exit 3

let () =
  let open Group_low in
  let s = ref { l_active = true; l_arrived = 0; l_departed = 0; l_leader = false; l_done = false; l_size = 4 } in
  try
    while true do
      let line = input_line stdin in
      match String.split_on_char ':' (String.trim line) with
      | [ "init" ] ->
          s := { l_active = true; l_arrived = 0; l_departed = 0; l_leader = false; l_done = false; l_size = 4 };
          Printf.printf "1:0:0:0:0:init\n%!"
      | [ "register" ] ->
          (match low_step_fn !s (A_register 0) with
           | Some (s', code) ->
               s := s';
               Printf.printf "%d:%d:%d:%d:%d:%d\n%!"
                 (if s'.l_active then 1 else 0) s'.l_arrived s'.l_departed
                 (if s'.l_leader then 1 else 0) (if s'.l_done then 1 else 0) code
           | None -> invalid "violated precondition")
      | [ "deposit" ] ->
          (match low_step_fn !s A_deposit with
           | Some (s', code) ->
               s := s';
               Printf.printf "%d:%d:%d:%d:%d:%d\n%!"
                 (if s'.l_active then 1 else 0) s'.l_arrived s'.l_departed
                 (if s'.l_leader then 1 else 0) (if s'.l_done then 1 else 0) code
           | None -> invalid "violated precondition")
      | [ "withdraw" ] ->
          (match low_step_fn !s A_withdraw with
           | Some (s', code) ->
               s := s';
               Printf.printf "%d:%d:%d:%d:%d:%d\n%!"
                 (if s'.l_active then 1 else 0) s'.l_arrived s'.l_departed
                 (if s'.l_leader then 1 else 0) (if s'.l_done then 1 else 0) code
           | None -> invalid "violated precondition")
      | [ "depart" ] ->
          (match low_step_fn !s A_depart with
           | Some (s', code) ->
               s := s';
               Printf.printf "%d:%d:%d:%d:%d:%d\n%!"
                 (if s'.l_active then 1 else 0) s'.l_arrived s'.l_departed
                 (if s'.l_leader then 1 else 0) (if s'.l_done then 1 else 0) code
           | None -> invalid "violated precondition")
      | _ -> invalid "expected init | register | deposit | withdraw | depart"
    done
  with End_of_file -> ()
