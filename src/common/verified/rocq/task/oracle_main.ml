(* OCaml driver for the extracted task-lifecycle oracle (task_low.ml).
 * Input: init FC FT A | release | ready | fail CUR | dispatch | consume | dec
 * Output: "code:state:fanin_released:fanout_released:active"
 * codes: 0 refused, 1 released, 2 ready, 3 claimed-failed, 4 dispatched,
 *        5 consumed, 6 decremented. *)
let () =
  let open Task_low in
  let s = ref { cstate = 7; c_fanin_count = 2; c_fanin_released = 0;
                c_fanout_total = 2; c_fanout_released = 0; c_active = 3 } in
  let show r st =
    Printf.printf "%d:%d:%d:%d:%d\n%!" r st.cstate st.c_fanin_released
      st.c_fanout_released st.c_active in
  (try while true do
    match String.split_on_char ' ' (String.trim (input_line stdin)) with
    | [ "init"; st; fc; ft; a ] ->
        s := { cstate = int_of_string st; c_fanin_count = int_of_string fc; c_fanin_released = 0;
               c_fanout_total = int_of_string ft; c_fanout_released = 0;
               c_active = int_of_string a };
        show 0 !s
    | [ "release" ] -> (match low_step_fn !s A_release_fanin with
        | Some (s', c) -> s := s'; show c s' | None -> exit 3)
    | [ "ready" ] -> (match low_step_fn !s A_mark_ready with
        | Some (s', c) -> s := s'; show c s' | None -> exit 3)
    | [ "fail"; cur ] -> (match low_step_fn !s (A_claim_failure (int_of_string cur)) with
        | Some (s', c) -> s := s'; show c s' | None -> exit 3)
    | [ "dispatch" ] -> (match low_step_fn !s A_claim_dispatch with
        | Some (s', c) -> s := s'; show c s' | None -> exit 3)
    | [ "consume" ] -> (match low_step_fn !s A_consume with
        | Some (s', c) -> s := s'; show c s' | None -> exit 3)
    | [ "dec" ] -> (match low_step_fn !s A_decrement with
        | Some (s', c) -> s := s'; show c s' | None -> exit 3)
    | _ -> exit 3
  done with End_of_file -> ())
