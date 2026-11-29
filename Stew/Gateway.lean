import LeanHttp
import Stew.Core
import Stew.Heartbeat
import Stew.Log
import Stew.Rest

/-!
# The gateway connection

One long-lived WebSocket to Discord. The loop below is the only place where
network events meet the pure logic: it decodes each message
(`Stew.Protocol.decode`), feeds events to `Stew.step`, drives the heartbeat
schedule (`Stew.Heartbeat`), and hands notices to the poster thread.

A leanhttp connection may only be used by one thread, so receiving and
heartbeating share this loop: `recv` gives up after `pollMs` without a
message, which lets the loop check whether a heartbeat is due.
-/

namespace Stew.Gateway

open LeanHttp Stew.Protocol

def defaultUrl : String := "wss://gateway.discord.gg"
def query : String := "/?v=10&encoding=json"

/-- `recv` returns at least this often, so the heartbeat can be checked. -/
def pollMs : Nat := 1000
/-- Heartbeats go out this much earlier than Discord's interval, to cover the
polling granularity and processing time. -/
def slackMs : Nat := 2000

def options : WebSocket.Options := {
  session := Rest.sessionConfig
  recvTimeout := .ofNat pollMs
  -- A GUILD_CREATE for a big server can be several megabytes.
  limits := { maxFrame := 16 <<< 20, maxMessage := 16 <<< 20 }
}

/-- What is needed to resume a session after a disconnect. -/
structure Resume where
  sessionId : String
  url : String
  seq : Option Nat

inductive Outcome where
  /-- Connect again, resuming if possible. `healthy` = the session got going,
  so the reconnect delay can be reset. -/
  | reconnect (resume : Option Resume) (healthy : Bool)
  | fatal (reason : String)

structure Ctx where
  token : String
  state : IO.Ref State
  notices : Std.Channel Notice

/-- Closing with 1000 or 1001 would end the session on Discord's side; any
other code keeps it resumable. -/
private def resumableClose : LeanWs.CloseCode := ⟨4000⟩

private def sendText (conn : WebSocket.Connection) (text : String) : IO Bool := do
  match ← conn.send (.text text) with
  | .ok () => return true
  | .error e => Log.warn s!"gateway send failed: {e}"; return false

/-- Wait up to `attempts * pollMs` for Discord's Hello; return its interval. -/
private def awaitHello (conn : WebSocket.Connection) (attempts : Nat := 15) : IO (Option Nat) := do
  for _ in [0:attempts] do
    match ← conn.recv with
    | .ok (some (.text text)) =>
        if let .ok (.hello interval) := decode text then return some interval
    | .ok none => return none
    | .ok (some (.binary _)) => pure ()
    | .error e => if e.kind != .timeout then return none
  return none

/-- Run one connection until it ends, returning what to do next. -/
def session (ctx : Ctx) (conn : WebSocket.Connection) (resume? : Option Resume) : IO Outcome := do
  let seqRef ← IO.mkRef (resume?.bind (·.seq))
  let sessionRef ← IO.mkRef (resume?.map fun r => (r.sessionId, r.url))
  let current : IO (Option Resume) := do
    let seq ← seqRef.get
    return (← sessionRef.get).map fun (sessionId, url) => { sessionId, url, seq }
  let some interval ← awaitHello conn
    | Log.warn "no Hello from Discord"; return .reconnect resume? false
  let opened ← match resume? with
    | some r => do Log.info "resuming session"; sendText conn (Protocol.resume ctx.token r.sessionId r.seq)
    | none => do Log.info "identifying"; sendText conn (Protocol.identify ctx.token)
  unless opened do return .reconnect resume? false
  let jitter ← IO.rand 0 interval
  let mut hb := Heartbeat.start (interval - slackMs) (← IO.monoMsNow) jitter
  let mut healthy := false
  repeat
    match ← conn.recv with
    | .ok (some (.text text)) =>
      match decode text with
      | .error err =>
          Log.warn s!"undecodable gateway message ({err}); reconnecting"
          return .reconnect (← current) healthy
      | .ok .heartbeatAck => hb := hb.ack
      | .ok .heartbeatRequest =>
          unless ← sendText conn (Protocol.heartbeat (← seqRef.get)) do
            return .reconnect (← current) healthy
      | .ok .reconnect =>
          Log.info "Discord asked for a reconnect"
          return .reconnect (← current) healthy
      | .ok (.invalidSession resumable) =>
          Log.warn s!"Discord invalidated the session (resumable: {resumable})"
          -- Discord asks for a random 1–5 s pause before identifying again.
          IO.sleep (1000 + (← IO.rand 0 4000)).toUInt32
          let resume ← current
          return .reconnect (if resumable then resume else none) healthy
      | .ok (.hello _) | .ok (.unknown _) => pure ()
      | .ok (.dispatch seq event) =>
          if seq.isSome then seqRef.set seq
          match event with
          | .ready selfId sessionId url =>
              sessionRef.set (some (sessionId, url))
              healthy := true
              Log.info s!"ready (bot user {selfId})"
          | .resumed =>
              healthy := true
              Log.info "session resumed"
          | _ => pure ()
          let (state, notice?) := step (← ctx.state.get) event
          ctx.state.set state
          if let some n := notice? then
            Log.info s!"{n.displayName} {if n.moved then "moved to" else "joined"} voice channel {n.channel}"
            discard <| ctx.notices.send n
    | .ok (some (.binary _)) => pure ()
    | .ok none =>
        let code := (← conn.closeInfo).map (·.code.code.toNat) |>.getD 1006
        match closeAction code with
        | .fatal reason => return .fatal s!"Discord closed the connection ({code}): {reason}"
        | .fresh =>
            Log.warn s!"Discord closed the connection ({code}); starting a new session"
            return .reconnect none healthy
        | .resume =>
            Log.warn s!"Discord closed the connection ({code})"
            return .reconnect (← current) healthy
    | .error e =>
        if e.kind != .timeout then
          Log.warn s!"gateway connection failed: {e}"
          return .reconnect (← current) healthy
    let (hb', action) := hb.tick (← IO.monoMsNow)
    hb := hb'
    match action with
    | .wait => pure ()
    | .send =>
        unless ← sendText conn (Protocol.heartbeat (← seqRef.get)) do
          return .reconnect (← current) healthy
    | .reconnect =>
        Log.warn "heartbeat not acknowledged; the connection is dead, reconnecting"
        return .reconnect (← current) healthy
  let resume ← current
  return .reconnect resume healthy

/-- Connect once (to the resume URL if there is one) and run the session. -/
def connectOnce (ctx : Ctx) (resume? : Option Resume) : IO Outcome := do
  let base := (resume?.map (·.url)).getD defaultUrl
  let some target := Target.parse? (base ++ query)
    | return .fatal s!"invalid gateway URL {base}"
  Log.info s!"connecting to {base}"
  match ← WebSocket.connect target options with
  | .error e =>
      Log.warn s!"could not connect: {e}"
      return .reconnect resume? false
  | .ok conn =>
      let outcome ← try session ctx conn resume?
        catch e => pure (.reconnect resume? false) <* Log.warn s!"gateway error: {e}"
      match outcome with
      | .fatal _ => conn.close
      | .reconnect _ _ => conn.close resumableClose
      return outcome

/-- Stay connected forever, backing off exponentially (up to a minute) while
connections keep failing. Returns only on a fatal error. -/
def run (ctx : Ctx) : IO String := do
  let mut resume? : Option Resume := none
  let mut delay := 1000
  repeat
    match ← connectOnce ctx resume? with
    | .fatal reason => return reason
    | .reconnect next healthy =>
        resume? := next
        if healthy then delay := 1000
        Log.info s!"reconnecting in {delay / 1000} s"
        IO.sleep delay.toUInt32
        unless healthy do delay := min (delay * 2) 60000
  return "stopped"

end Stew.Gateway
