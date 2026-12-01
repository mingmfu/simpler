(* OCaml driver for the extracted host_log queue oracle (log_low.ml).
 * Input: init C | publish | pop | gap | stop. Output: "code:published:consumed:tokens"
 * codes: 1 published, 2 refused-full, 3 popped, 4 pop-empty, 5 gap-token, 6 stop. *)
let () =
  let open Log_low in
  let s = ref { c_capacity = 8; c_published = 0; c_consumed = 0; c_tokens = 0 } in
  let show r st = Printf.printf "%d:%d:%d:%d\n%!" r st.c_published st.c_consumed st.c_tokens in
  (try while true do
    match String.split_on_char ' ' (String.trim (input_line stdin)) with
    | [ "init"; c ] ->
        s := { c_capacity = int_of_string c; c_published = 0; c_consumed = 0; c_tokens = 0 };
        show 1 !s
    | [ "publish" ] ->
        (match low_step_fn !s A_publish with
         | Some (s', code) -> s := s'; show code s'
         | None -> prerr_endline "bad"; exit 3)
    | [ "pop" ] ->
        (match low_step_fn !s A_pop with
         | Some (s', code) -> s := s'; show code s'
         | None -> prerr_endline "bad"; exit 3)
    | [ "gap" ] ->
        (match low_step_fn !s A_gap_wait with
         | Some (s', code) -> s := s'; show code s'
         | None -> prerr_endline "bad"; exit 3)
    | [ "stop" ] ->
        (match low_step_fn !s (A_stop true) with
         | Some (s', code) -> s := s'; show code s'
         | None -> prerr_endline "bad"; exit 3)
    | _ -> prerr_endline "bad"; exit 3
  done with End_of_file -> ())
