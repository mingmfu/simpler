(* OCaml driver for the extracted control-command decision oracle
 * (control_low.ml, extracted from ControlLow.low_step_fn).
 *
 * Input protocol on stdin, one action per line:
 *   init           reset to a fresh unpoisoned IDLE mailbox
 *   admit O|R      try to admit (R = retiring)
 *   wait D         one wait spin (D = 1 means the deadline fired)
 *   done E         the DONE disposition with error slot E
 *   poison         set the process-wide poison flag
 * Output after each action: "code:state:poison:pending:result" where
 * state is 0/1/2 and result: 1 admitted, 0 refused, 2 DONE, 3 timeout,
 * 4 keep, 5 writes IDLE, 6 poison set. *)

let invalid message =
  prerr_endline ("control oracle: " ^ message);
  exit 3

let () =
  let open Control_low in
  let s = ref { l_code = 0; l_poison = false; l_pending = false } in
  let show r st =
    Printf.printf "%d:%s:%d:%d\n%!" r (match st.l_code with
                                        | 0 -> "0" | 1 -> "1" | 2 -> "2"
                                        | n -> string_of_int n)
      (if st.l_poison then 1 else 0) (if st.l_pending then 1 else 0)
  in
  try
    while true do
      let line = input_line stdin in
      match String.split_on_char ' ' (String.trim line) with
      | [ "init" ] ->
          s := { l_code = 0; l_poison = false; l_pending = false };
          show 1 !s
      | [ "admit"; r ] ->
          let retiring = match r with "R" -> true | _ -> false in
          (match low_step_fn !s (A_admit retiring) with
           | Some (s', code) -> s := s'; show code s'
           | None -> invalid "violated precondition")
      | [ "wait"; d ] ->
          let d = int_of_string d in
          (match low_step_fn !s (A_wait d) with
           | Some (s', code) -> s := s'; show code s'
           | None -> invalid "violated precondition")
      | [ "done"; e ] ->
          let e = int_of_string e in
          (match low_step_fn !s (A_done e) with
           | Some (s', code) -> s := s'; show code s'
           | None -> invalid "violated precondition")
      | [ "poison" ] ->
          (match low_step_fn !s A_poison with
           | Some (s', code) -> s := s'; show code s'
           | None -> invalid "violated precondition")
      | _ -> invalid "expected init | admit O|R | wait D | done E | poison"
    done
  with End_of_file -> ()
