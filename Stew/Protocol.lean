import Lean.Data.Json
import Stew.Voice

/-!
# Discord gateway protocol (v10, JSON encoding)

Every gateway message is a JSON object `{"op": …, "d": …, "s": …, "t": …}`:
`op` is the opcode, `d` the data, and for dispatches (opcode 0) `t` names the
event and `s` is its sequence number, which heartbeats and resumes echo back.

This module turns received text into typed values and builds the payloads the
bot sends. It is pure; the network lives in `Stew.Gateway`.
Reference: https://docs.discord.com/developers/events/gateway
-/

namespace Stew.Protocol

open Lean (Json)
open Stew.Voice (Snowflake VoiceState)

/-! ## Opcodes and intents -/

def opDispatch : Nat := 0
def opHeartbeat : Nat := 1
def opIdentify : Nat := 2
def opResume : Nat := 6
def opReconnect : Nat := 7
def opInvalidSession : Nat := 9
def opHello : Nat := 10
def opHeartbeatAck : Nat := 11

/-- Intents select which events Discord sends. Neither of these is
"privileged", so no extra approval is needed in the developer portal. -/
def intentGuilds : Nat := 1 <<< 0
def intentGuildVoiceStates : Nat := 1 <<< 7
def intents : Nat := intentGuilds ||| intentGuildVoiceStates

/-! ## Received messages -/

/-- An event the bot reacts to (opcode 0, by name in `t`). -/
inductive Event where
  | ready (selfId sessionId resumeUrl : String)
  | resumed
  /-- `GUILD_CREATE`: everyone currently in a voice channel of a server. -/
  | guildSnapshot (guild : Snowflake) (states : List VoiceState)
  | voiceState (guild user : Snowflake) (channel : Option Snowflake) (isBot : Bool)
      (displayName : String)
  | other (name : String)
  deriving Repr

inductive Inbound where
  | hello (heartbeatInterval : Nat)
  | heartbeatAck
  /-- Discord asking for a heartbeat right now. -/
  | heartbeatRequest
  /-- Discord asking the bot to reconnect and resume. -/
  | reconnect
  | invalidSession (resumable : Bool)
  | dispatch (seq : Option Nat) (event : Event)
  | unknown (op : Nat)
  deriving Repr

private def field? (j : Json) (key : String) : Option Json :=
  match j.getObjVal? key with
  | .ok Json.null => none
  | .ok v => some v
  | .error _ => none

private def str? (j : Json) (key : String) : Option String :=
  (field? j key).bind fun v => v.getStr?.toOption

private def need (what : String) : Option α → Except String α
  | some v => .ok v
  | none => .error s!"missing {what}"

/-- The name to show in logs: server nickname, else display name, else username. -/
private def displayName (d : Json) : String :=
  let member := field? d "member"
  let user := member.bind (field? · "user")
  (member.bind (str? · "nick")) <|> (user.bind (str? · "global_name"))
    <|> (user.bind (str? · "username")) |>.getD "someone"

def decodeEvent (name : String) (d : Json) : Except String Event := do
  match name with
  | "READY" =>
      let user ← need "READY user" (field? d "user")
      return .ready (← need "user id" (str? user "id"))
        (← need "session_id" (str? d "session_id"))
        (← need "resume_gateway_url" (str? d "resume_gateway_url"))
  | "RESUMED" => return .resumed
  | "GUILD_CREATE" =>
      let guild ← need "guild id" (str? d "id")
      let states : List VoiceState := match field? d "voice_states" with
        | some (Json.arr xs) => xs.toList.filterMap fun s =>
            match str? s "user_id", str? s "channel_id" with
            | some user, some channel => some { user, channel }
            | _, _ => none
        | _ => []
      return .guildSnapshot guild states
  | "VOICE_STATE_UPDATE" =>
      match str? d "guild_id" with
      | none => return .other name  -- a direct-message call, not a server
      | some guild =>
        let user ← need "user_id" (str? d "user_id")
        let isBot := ((field? d "member").bind (field? · "user")).bind
          (fun u => (field? u "bot").bind (·.getBool?.toOption)) |>.getD false
        return .voiceState guild user (str? d "channel_id") isBot (displayName d)
  | _ => return .other name

/-- Decode one text message from the gateway. -/
def decode (text : String) : Except String Inbound := do
  let j ← Json.parse text
  let op ← j.getObjValAs? Nat "op"
  let d := (field? j "d").getD Json.null
  if op == opDispatch then
    let name ← need "event name" (str? j "t")
    let seq := (field? j "s").bind fun s => (Lean.fromJson? s : Except String Nat).toOption
    return .dispatch seq (← decodeEvent name d)
  else if op == opHello then
    return .hello (← d.getObjValAs? Nat "heartbeat_interval")
  else if op == opHeartbeatAck then return .heartbeatAck
  else if op == opHeartbeat then return .heartbeatRequest
  else if op == opReconnect then return .reconnect
  else if op == opInvalidSession then return .invalidSession (d.getBool?.toOption.getD false)
  else return .unknown op

/-! ## Sent messages -/

private def payload (op : Nat) (d : Json) : String :=
  (Json.mkObj [("op", op), ("d", d)]).compress

def identify (token : String) : String :=
  payload opIdentify <| Json.mkObj [
    ("token", token),
    ("intents", intents),
    ("properties", Json.mkObj [("os", "linux"), ("browser", "stew"), ("device", "stew")])]

def resume (token sessionId : String) (seq : Option Nat) : String :=
  payload opResume <| Json.mkObj [
    ("token", token), ("session_id", sessionId), ("seq", Lean.toJson seq)]

def heartbeat (seq : Option Nat) : String := payload opHeartbeat (Lean.toJson seq)

/-! ## Close codes

When Discord closes the connection it says why, with a code in 4000–4014.
Some mean "fix your configuration" and retrying would only fail again. -/

inductive CloseAction where
  /-- Reconnect and resume the session (missed events are replayed). -/
  | resume
  /-- Reconnect with a brand-new session. -/
  | fresh
  /-- Stop: retrying cannot succeed. -/
  | fatal (reason : String)
  deriving Repr, DecidableEq

def closeAction : Nat → CloseAction
  | 4004 => .fatal "authentication failed: the bot token is invalid"
  | 4007 => .fresh  -- invalid sequence number on resume
  | 4009 => .fresh  -- session timed out
  | 4010 => .fatal "invalid shard"
  | 4011 => .fatal "sharding required (the bot is in too many servers for one connection)"
  | 4012 => .fatal "invalid gateway API version"
  | 4013 => .fatal "invalid intents"
  | 4014 => .fatal "disallowed intents: enable them in the developer portal"
  | _ => .resume

end Stew.Protocol
