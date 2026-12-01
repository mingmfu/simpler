(* OCaml driver for the extracted transport-credit oracle (tp_low.ml).
 * Input: init MAX | enq B | complete B | poll | pollnone
 * Output: "code:max:pending:queue"
 * codes: 1 enqueued, 2 refused, 3 settled, 4 unknown-ticket noop, 5 took, 6 none. *)
let () =
  let open Tp_low in
  let s = ref { k_max = 1000; k_pending = 0; k_queue = 0 } in
  let show r st = Printf.printf "%d:%d:%d:%d\n%!" r st.k_max st.k_pending st.k_queue in
  (try while true do
    match String.split_on_char ' ' (String.trim (input_line stdin)) with
    | [ "init"; m ] ->
        s := { k_max = int_of_string m; k_pending = 0; k_queue = 0 }; show 0 !s
    | [ "enq"; b ] -> (match low_step_fn !s (A_enqueue (int_of_string b)) with
        | Some (s', c) -> s := s'; show c s' | None -> exit 3)
    | [ "complete"; b ] -> (match low_step_fn !s (A_complete (int_of_string b)) with
        | Some (s', c) -> s := s'; show c s' | None -> exit 3)
    | [ "poll" ] -> (match low_step_fn !s (A_poll true) with
        | Some (s', c) -> s := s'; show c s' | None -> exit 3)
    | [ "pollnone" ] -> (match low_step_fn !s (A_poll false) with
        | Some (s', c) -> s := s'; show c s' | None -> exit 3)
    | _ -> exit 3
  done with End_of_file -> ())
