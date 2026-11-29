import Stew

/-!
A live check against Discord that needs no bot token. It proves the whole
stack (TCP, TLS, HTTP upgrade, WebSocket, gateway JSON) works on this machine:

1. HTTPS: a channel lookup with a fake token must be refused with 401.
2. Gateway: connect, receive Hello, send a heartbeat and receive its ACK
   (allowed before identifying), then identify with a fake token and expect
   Discord to close the connection with code 4004 "authentication failed".
-/

open Stew Stew.Protocol LeanHttp

def fail (msg : String) : IO UInt32 := do IO.println s!"FAIL  {msg}"; return 1

/-- Receive until `pick` accepts a message, the connection closes, or ~15 s pass. -/
def awaitMessage (conn : WebSocket.Connection) (pick : Inbound → Bool) : IO (Option Inbound) := do
  for _ in [0:15] do
    match ← conn.recv with
    | .ok (some (.text t)) =>
        if let .ok msg := decode t then if pick msg then return some msg
    | .ok none => return none
    | _ => pure ()
  return none

def main : IO UInt32 := do
  IO.println s!"libcurl: {(← LeanHttp.version).toOption.getD "?"}"
  match ← Rest.getChannel "not-a-real-token" "1" with
  | .error e =>
      if (e.splitOn "(401)").length > 1 then IO.println "ok    HTTPS: fake token refused with 401"
      else return ← fail s!"HTTPS: unexpected result: {e}"
  | .ok _ => return ← fail "HTTPS: fake token was accepted?"
  unless ← WebSocket.supported do
    IO.println "SKIP  gateway: this libcurl has no WebSocket support (run scripts/build-curl.sh)"
    return 3
  let some target := Target.parse? (Gateway.defaultUrl ++ Gateway.query) | return ← fail "URL"
  match ← WebSocket.connect target Gateway.options with
  | .error e => fail s!"gateway: could not connect: {e}"
  | .ok conn =>
    let some (.hello interval) ← awaitMessage conn (fun | .hello _ => true | _ => false)
      | conn.close; return ← fail "gateway: no Hello"
    IO.println s!"ok    gateway: Hello, heartbeat interval {interval} ms"
    discard <| conn.send (.text (heartbeat none))
    let some _ ← awaitMessage conn (fun | .heartbeatAck => true | _ => false)
      | conn.close; return ← fail "gateway: no heartbeat ACK"
    IO.println "ok    gateway: heartbeat acknowledged"
    discard <| conn.send (.text (identify "not-a-real-token"))
    let _ ← awaitMessage conn (fun _ => false)
    let code := (← conn.closeInfo).map (·.code.code.toNat)
    conn.close
    match code with
    | some 4004 =>
        IO.println s!"ok    gateway: fake token closed with 4004 → {repr (closeAction 4004)}"
        return 0
    | other => fail s!"gateway: expected close 4004, got {repr other}"
