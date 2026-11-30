(* OCaml driver for the extracted CreditCallGate oracle
 * (credit_gate_low.ml, extracted from CreditLow.low_step_fn).
 *
 * Input protocol on stdin, one action per line:
 *   init           initialize the gate (Open, zero calls)
 *   admit:K        admission attempt with kind K (0 Ordinary, 1 Cancel)
 *   return         an admitted call returned
 *   close          close_credit_gate entry (claim)
 *   cancel_done    the owner's cancel callback returned
 *   detach         the final detach after the drain
 * Output after each action: "state:calls:code" of the successor. *)

let invalid message =
  prerr_endline ("credit-gate oracle: " ^ message);
  exit 3

let state = ref { Credit_gate_low.g_state = 0; g_calls = 0 }

let () =
  try
    while true do
      let line = input_line stdin in
      let next =
        match String.split_on_char ':' (String.trim line) with
        | [ "init" ] -> state := { Credit_gate_low.g_state = 0; g_calls = 0 }; None
        | [ "admit"; k ] ->
            let kind = int_of_string k in
            let a = Credit_gate_low.A_admit kind in
            Some (Credit_gate_low.low_step_fn !state a)
        | [ "return" ] -> Some (Credit_gate_low.low_step_fn !state Credit_gate_low.A_return)
        | [ "close" ] ->
            Some (Credit_gate_low.low_step_fn !state Credit_gate_low.A_close_claim)
        | [ "cancel_done" ] ->
            Some (Credit_gate_low.low_step_fn !state Credit_gate_low.A_cancel_done)
        | [ "detach" ] -> Some (Credit_gate_low.low_step_fn !state Credit_gate_low.A_detach)
        | _ -> invalid "expected init | admit:K | return | close | cancel_done | detach"
      in
      match next with
      | None -> Printf.printf "0:0:init\n%!"
      | Some None -> Printf.printf "violated\n%!"
      | Some (Some (s', code)) ->
          state := s';
          Printf.printf "%d:%d:%d\n%!" s'.Credit_gate_low.g_state s'.Credit_gate_low.g_calls code
      | _ -> invalid "unreachable"
    done
  with End_of_file -> ()
