open Predicate_low

(* Unsigned decimal inputs and outputs use all 64 bits. *)
let rec positive x =
  if x = 1L then XH else
    let rest = positive (Int64.shift_right_logical x 1) in
    if Int64.logand x 1L = 0L then XO rest else XI rest
let number x = if x = 0L then N0 else Npos (positive x)
let rec bits = function
  | XH -> 1L
  | XO p -> Int64.shift_left (bits p) 1
  | XI p -> Int64.logor (Int64.shift_left (bits p) 1) 1L
let show = function N0 -> 0L | Npos p -> bits p
let rec run () =
  match input_line stdin with
  | line ->
    (match String.split_on_char ' ' line with
     | [op;d;w;b;s;o;e] ->
       let parse s = number (Int64.of_string ("0u" ^ s)) in
       (match addr (parse op) (parse d) (parse w) (parse b) (parse s) (parse o) (parse e) with
        | Some value -> Printf.printf "1 %Lu\n%!" (show value)
        | None -> print_endline "0 0")
     | _ -> failwith "expected op declared width base start offset extent");
    run ()
  | exception End_of_file -> ()
let () = run ()
