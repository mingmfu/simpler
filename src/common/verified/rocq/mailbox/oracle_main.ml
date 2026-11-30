(* OCaml driver for the extracted mailbox decision oracle
 * (mailbox_low.ml, extracted from MailboxLow.low_step_fn).
 *
 * Input protocol on stdin, one action per line:
 *   init           zero the cursor pair
 *   claim          producer claims the next ticket (capacity-bounded)
 *   publish:I      the claimant of ticket I publishes it
 *   pop            the consumer decides a pop (empty/gap/ready)
 * Output after each action: "head:tail:code" with codes
 *   0 refused (full / double publish), 1 claim won, 2 published,
 *   3 empty, 4 gap, 5 ready (tail advanced). *)

let invalid message =
  prerr_endline ("mailbox oracle: " ^ message);
  exit 3

let () =
  let open Mailbox_low in
  let s = ref { l_cap = 4; l_head = 0; l_tail = 0; l_seqs = (fun _ -> 0) } in
  try
    while true do
      let line = input_line stdin in
      match String.split_on_char ':' (String.trim line) with
      | [ "init" ] ->
          s := { l_cap = 4; l_head = 0; l_tail = 0; l_seqs = (fun _ -> 0) };
          Printf.printf "0:0:init\n%!"
      | [ "claim" ] ->
          (match low_step_fn !s A_claim with
           | Some (s', code) ->
               s := s';
               Printf.printf "%d:%d:%d\n%!" s'.l_head s'.l_tail code
           | None -> invalid "violated precondition")
      | [ "publish"; i ] ->
          (match low_step_fn !s (A_publish (int_of_string i)) with
           | Some (s', code) ->
               s := s';
               Printf.printf "%d:%d:%d\n%!" s'.l_head s'.l_tail code
           | None -> invalid "violated precondition")
      | [ "pop" ] ->
          (match low_step_fn !s A_pop with
           | Some (s', code) ->
               s := s';
               Printf.printf "%d:%d:%d\n%!" s'.l_head s'.l_tail code
           | None -> invalid "violated precondition")
      | _ -> invalid "expected init | claim | publish:I | pop"
    done
  with End_of_file -> ()
