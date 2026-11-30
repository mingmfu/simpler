(* OCaml driver for the extracted lifecycle decision oracle
 * (lifecycle_low.ml, extracted from the SimplerLifecycle decisions).
 *
 * Input protocol on stdin, one command per line:
 *   first:P        fatal first-election decision on pre-value P (0/1)
 *   complete:P     completion gate on fatal-visible P (0/1)
 *   fit:C:B        retained fit decision on (capacity, bytes)
 *   pin:RC         free-outcome classification on return code RC
 * Output per command: the decision as 0/1. *)

let invalid message =
  prerr_endline ("lifecycle oracle: " ^ message);
  exit 3

let () =
  let open Lifecycle_low in
  try
    while true do
      let line = input_line stdin in
      match String.split_on_char ':' (String.trim line) with
      | [ "first"; p ] ->
          Printf.printf "%d\n%!" (if fatal_first_fn (int_of_string p <> 0) then 1 else 0)
      | [ "complete"; p ] ->
          Printf.printf "%d\n%!" (if fatal_complete_fn (int_of_string p <> 0) then 1 else 0)
      | [ "fit"; c; b ] ->
          Printf.printf "%d\n%!" (if rss_fits_fn (int_of_string c) (int_of_string b) then 1 else 0)
      | [ "pin"; rc ] ->
          Printf.printf "%d\n%!" (if rss_pin_fn (int_of_string rc) then 1 else 0)
      | _ -> invalid "expected first:P | complete:P | fit:C:B | pin:RC"
    done
  with End_of_file -> ()
