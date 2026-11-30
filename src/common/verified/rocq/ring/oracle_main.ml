(* OCaml driver for the extracted ring-allocator decision oracle
 * (ring_low.ml, extracted from RingLow.low_step_fn).
 *
 * Input protocol on stdin, one action per line:
 *   init            rewind every cursor (size 4096)
 *   bump B          allocate B bytes (forward / wrap / full)
 *   release I       release the FIFO slot at position I
 *   reset           the fail-closed rewind
 * Output after each action: "top:tail:frontier:code" with codes:
 *   0 full/refused, 1 forward, 2 wrap, 3 consumed, 4 idempotent
 *   no-op, 5 rewound, 6 reset refused. *)

let invalid message =
  prerr_endline ("ring oracle: " ^ message);
  exit 3

let () =
  let open Ring_low in
  let s = ref { l_size = 4096; l_top = 0; l_tail = 0; l_released = []; l_frontier = 0 } in
  try
    while true do
      let line = input_line stdin in
      let parts = String.split_on_char ' ' (String.trim line) in
      match parts with
      | [ "init" ] ->
          s := { l_size = 4096; l_top = 0; l_tail = 0; l_released = []; l_frontier = 0 };
          Printf.printf "0:0:0:init\n%!"
      | [ "bump"; b ] ->
          let b = int_of_string b in
          (match low_step_fn !s (A_bump b) with
           | Some (s', code) ->
               s := s';
               Printf.printf "%d:%d:%d:%d\n%!" s'.l_top s'.l_tail s'.l_frontier code
           | None -> invalid "violated precondition")
      | [ "release"; i ] ->
          let i = int_of_string i in
          (match low_step_fn !s (A_release i) with
           | Some (s', code) ->
               s := s';
               Printf.printf "%d:%d:%d:%d\n%!" s'.l_top s'.l_tail s'.l_frontier code
           | None -> invalid "violated precondition")
      | [ "reset" ] ->
          (match low_step_fn !s A_reset with
           | Some (s', code) ->
               s := s';
               Printf.printf "%d:%d:%d:%d\n%!" s'.l_top s'.l_tail s'.l_frontier code
           | None -> invalid "violated precondition")
      | _ -> invalid "expected init | bump B | release I | reset"
    done
  with End_of_file -> ()
