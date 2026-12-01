(* OCaml driver for the extracted tensor-map overlay oracle (tm_low.ml).
 * Input lines: "insert CODE p1,c1 p2,c2 ..." | "erase OWNER p1,c1 ..."
 * Output: the resulting entry list as p1:c1,p2:c2,... *)
let parse_entries toks =
  List.filter_map (fun t ->
    match String.split_on_char ',' t with
    | [ p; c ] -> Some (int_of_string p, int_of_string c)
    | _ -> None) toks

let show entries =
  print_string (String.concat "," (List.map (fun (p, c) -> Printf.sprintf "%d:%d" p c) entries));
  print_newline ()

let () =
  let open Tm_low in
  (try while true do
    match String.split_on_char ' ' (String.trim (input_line stdin)) with
    | "insert" :: code :: rest ->
        show (insert_overlay (parse_entries rest) (int_of_string code))
    | "erase" :: owner :: rest ->
        show (erase_owner (parse_entries rest) (int_of_string owner))
    | _ -> exit 3
  done with End_of_file -> ())
