import Stew
import Cli

open Cli Stew

/-- Post notices one at a time, in order, on a thread of its own so that a slow
or rate-limited request never delays the gateway's heartbeats. -/
partial def poster (token channelId : String) (notices : Std.Channel Notice) : IO Unit := do
  let n ← IO.wait (← notices.recv)
  match ← Rest.postMessage token channelId n.text with
  | .ok () => pure ()
  | .error e => Log.error s!"could not post announcement: {e}"
  poster token channelId notices

def usage : String := "usage: stew [-c <credentials file>]

Announces in the given text channel whenever someone joins a voice channel
in that channel's server. The credentials file (default: credentials.yaml)
must contain these two lines, with your own values in the quotes:

  token: \"your-bot-token\"
  channel_id: \"1234567890123456789\"

See README.md for setting up the bot."

def DEFAULT_CREDENTIALS_PATH : String := "credentials.yaml"

def runStew (p : Parsed) : IO UInt32 := do
  let credentialsFilename :=
    match p.flag? "credentialsFilename" with
    | some flag => flag.as! String
    | none => DEFAULT_CREDENTIALS_PATH
  Log.info s!"credentials file: {credentialsFilename}"
  let text ← IO.FS.readFile credentialsFilename
  let Except.ok credentials := Credentials.load text
    | Log.error s!"{credentialsFilename} is not a valid credentials file"; return 2
  let token := credentials.token
  let channelId := credentials.channel_id
  if token.isEmpty || channelId.isEmpty || !channelId.all Char.isDigit then
    IO.eprintln usage
    return 2
  unless ← LeanHttp.WebSocket.supported do
    let version := (← LeanHttp.version).toOption.getD "unknown"
    Log.error s!"the loaded libcurl ({version}) was built without WebSocket support. \
      Run scripts/build-curl.sh, or point LEANHTTP_LIB at a libcurl that lists wss."
    return 1
  match ← Rest.getChannel token channelId with
  | .error e => Log.error e; return 1
  | .ok channel =>
    let some guild := channel.guildId
      | Log.error s!"channel {channelId} is not in a server"; return 1
    Log.info s!"announcing voice joins in #{channel.name} (server {guild})"
    let notices ← Std.Channel.new
    discard <| IO.asTask (poster token channelId notices) .dedicated
    let state ← IO.mkRef ({ watchGuild := guild } : State)
    let reason ← Gateway.run { token, state, notices }
    Log.error reason
    return 1

def stewCmd : Cmd := `[Cli|
  stew VIA runStew; ["0.1.0"]
  "Announces when someone joins a voice channel."

  FLAGS:
    c, credentialsFilename : String; "Path to the credentials file (default: credentials.yaml)."
]

def main (args : List String) : IO UInt32 := do
  stewCmd.validate args
