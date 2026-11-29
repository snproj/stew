import Stew

/-!
Scenario tests: real-shaped gateway messages (as documented at
https://docs.discord.com/developers/events/gateway-events) go through the
same decoder and decision function the bot uses. No network.
-/

open Stew Stew.Protocol

def guild := "1000"
def otherGuild := "2000"
def botId := "9"

/-- A `VOICE_STATE_UPDATE` dispatch. -/
def voice (seq : Nat) (g user : String) (channel : Option String) (name : String)
    (isBot := false) (muted := false) : String :=
  let ch := match channel with | some c => s!"\"{c}\"" | none => "null"
  s!"\{\"op\":0,\"s\":{seq},\"t\":\"VOICE_STATE_UPDATE\",\"d\":\{\"guild_id\":\"{g}\",\
    \"channel_id\":{ch},\"user_id\":\"{user}\",\"self_mute\":{muted},\"self_deaf\":false,\
    \"member\":\{\"nick\":null,\"user\":\{\"id\":\"{user}\",\"username\":\"{name}\",\
    \"global_name\":\"{name}\",\"bot\":{isBot}}}}}"

def ready : String :=
  s!"\{\"op\":0,\"s\":1,\"t\":\"READY\",\"d\":\{\"v\":10,\"user\":\{\"id\":\"{botId}\",\
    \"username\":\"stew\",\"bot\":true},\"guilds\":[\{\"id\":\"{guild}\",\"unavailable\":true}],\
    \"session_id\":\"abc\",\"resume_gateway_url\":\"wss://gateway-us-east1-b.discord.gg\"}}"

def guildCreate : String :=
  s!"\{\"op\":0,\"s\":2,\"t\":\"GUILD_CREATE\",\"d\":\{\"id\":\"{guild}\",\"name\":\"Test\",\
    \"voice_states\":[\{\"user_id\":\"11\",\"channel_id\":\"100\",\"self_mute\":false}]}}"

structure Check where
  name : String
  message : String
  expect : Option String  -- the posted text, if any

def checks : List Check := [
  ⟨"READY is silent", ready, none⟩,
  ⟨"GUILD_CREATE snapshot is silent", guildCreate, none⟩,
  ⟨"someone already in voice mutes: silent", voice 3 guild "11" (some "100") "alice" (muted := true), none⟩,
  ⟨"a new person joins", voice 4 guild "12" (some "100") "bob", some "🔊 @everyone <@12> joined <#100>"⟩,
  ⟨"the same event again (replay): silent", voice 4 guild "12" (some "100") "bob", none⟩,
  ⟨"they switch channel", voice 5 guild "12" (some "200") "bob", some "🔊 @everyone <@12> moved to <#200>"⟩,
  ⟨"they leave: silent", voice 6 guild "12" none "bob", none⟩,
  ⟨"they come back", voice 7 guild "12" (some "100") "bob", some "🔊 @everyone <@12> joined <#100>"⟩,
  ⟨"a bot joins: silent", voice 8 guild "13" (some "100") "music" (isBot := true), none⟩,
  ⟨"the bot itself: silent", voice 9 guild botId (some "100") "stew", none⟩,
  ⟨"a join in another server: silent", voice 10 otherGuild "14" (some "300") "carol", none⟩,
  ⟨"a DM call (no guild): silent",
    "{\"op\":0,\"s\":11,\"t\":\"VOICE_STATE_UPDATE\",\"d\":{\"channel_id\":\"5\",\"user_id\":\"15\"}}", none⟩
]

def decodeChecks : List (String × String × (Inbound → Bool)) := [
  ("Hello", "{\"op\":10,\"d\":{\"heartbeat_interval\":41250},\"s\":null,\"t\":null}",
    fun | .hello 41250 => true | _ => false),
  ("Heartbeat ACK", "{\"op\":11}", fun | .heartbeatAck => true | _ => false),
  ("Heartbeat request", "{\"op\":1,\"d\":null}", fun | .heartbeatRequest => true | _ => false),
  ("Reconnect", "{\"op\":7,\"d\":null}", fun | .reconnect => true | _ => false),
  ("Invalid session (resumable)", "{\"op\":9,\"d\":true}", fun | .invalidSession true => true | _ => false),
  ("Invalid session (not resumable)", "{\"op\":9,\"d\":false}", fun | .invalidSession false => true | _ => false),
  ("Dispatch sequence number", ready, fun | .dispatch (some 1) (.ready "9" "abc" _) => true | _ => false)
]

def main : IO UInt32 := do
  let mut failures := 0
  for (name, text, ok) in decodeChecks do
    match decode text with
    | .ok msg =>
        if ok msg then IO.println s!"ok    decode {name}"
        else failures := failures + 1; IO.println s!"FAIL  decode {name}: got {repr msg}"
    | .error e => failures := failures + 1; IO.println s!"FAIL  decode {name}: {e}"
  let mut state : State := { watchGuild := guild }
  for c in checks do
    match decode c.message with
    | .ok (.dispatch _ event) =>
        let (state', notice?) := step state event
        state := state'
        let got := notice?.map Notice.text
        if got == c.expect then IO.println s!"ok    {c.name}"
        else
          failures := failures + 1
          IO.println s!"FAIL  {c.name}: expected {repr c.expect}, got {repr got}"
    | other =>
        failures := failures + 1
        IO.println s!"FAIL  {c.name}: decoded as {repr other}"
  let payloads := [
    ("identify", identify "TOKEN",
      "{\"d\":{\"intents\":129,\"properties\":{\"browser\":\"stew\",\"device\":\"stew\",\"os\":\"linux\"},\"token\":\"TOKEN\"},\"op\":2}"),
    ("heartbeat (no events yet)", heartbeat none, "{\"d\":null,\"op\":1}"),
    ("heartbeat", heartbeat (some 42), "{\"d\":42,\"op\":1}"),
    ("resume", resume "TOKEN" "abc" (some 7),
      "{\"d\":{\"seq\":7,\"session_id\":\"abc\",\"token\":\"TOKEN\"},\"op\":6}")]
  for (name, got, expected) in payloads do
    if got == expected then IO.println s!"ok    encode {name}"
    else failures := failures + 1; IO.println s!"FAIL  encode {name}: {got}"
  IO.println s!"{failures} failure(s)"
  return if failures == 0 then 0 else 1
