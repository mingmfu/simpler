(* OCaml driver for the extracted module-cache oracle (mc_low.ml).
 * Input: "load HIT|MISS CODE id1,a1 id2,a2 ..." | "prune id1,a1 ..."
 * Output: the resulting entry list then the decision code. *)
let parse toks =
  List.filter_map (fun t ->
    match String.split_on_char ':' t with
    | [ i; a ] -> Some (int_of_string i, a = "1" || a = "true")
    | _ -> None) toks
let show entries code =
  print_string (String.concat "," (List.map (fun (i, a) -> Printf.sprintf "%d:%s" i (if a then "1" else "0")) entries));
  Printf.printf "|%d\n" code
let () =
  let open Mc_low in
  (try while true do
    match String.split_on_char ' ' (String.trim (input_line stdin)) with
    | "load" :: hit :: code :: rest when rest <> [] ->
        let (es, c) = cache_load (parse rest) (String.uppercase_ascii hit = "HIT") (int_of_string code) in
        show es c
    | "load" :: hit :: code :: [] ->
        let (es, c) = cache_load [] (String.uppercase_ascii hit = "HIT") (int_of_string code) in
        show es c
    | "prune" :: rest when rest <> [] -> show (cache_prune (parse rest)) 0
    | "prune" :: [] -> show (cache_prune []) 0
    | _ -> exit 3
  done with End_of_file -> ())
