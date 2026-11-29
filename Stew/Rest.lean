import LeanHttp
import Stew.Log

/-!
# Discord's HTTP API

Ordinary HTTPS requests, used for the two things the gateway cannot do: look up
the notice channel at start-up and post the announcements.
Reference: https://docs.discord.com/developers/reference
-/

namespace Stew.Rest

open LeanHttp Std.Http
open Lean (Json)

/-- Discord requires bots to identify themselves in this format. -/
def userAgent : Header.Value := headerValue!"DiscordBot (stew, 0.1.0)"

def sessionConfig : Session.Config := { userAgent }

private def channelsUri : URI := uri!"https://discord.com/api/v10/channels"

private def authorized (req : Request) (token : String) : Except String Request :=
  match req.header? headerName!"Authorization" s!"Bot {token}" with
  | some req => .ok req
  | none => .error "`token` in the credentials file contains characters that cannot appear in \
      an HTTP header"

private def bodyText (resp : Response) : String :=
  (String.fromUTF8? resp.body).getD s!"<{resp.body.size} bytes>"

private def send (req : Request) (token : String) : IO (Except String Response) := do
  match authorized req token with
  | .error e => return .error e
  | .ok req =>
    match ← LeanHttp.request req sessionConfig with
    | .ok resp => return .ok resp
    | .error e => return .error s!"could not reach Discord: {e}"

structure Channel where
  id : String
  name : String
  guildId : Option String

/-- Look up a channel, translating the usual failures into advice. -/
def getChannel (token channelId : String) : IO (Except String Channel) := do
  match ← send ((Request.get channelsUri).segment channelId) token with
  | .error e => return .error e
  | .ok resp =>
    match resp.statusCode with
    | 200 =>
        return (do
          let j ← Json.parse (bodyText resp)
          let name := (j.getObjValAs? String "name").toOption.getD channelId
          let guildId := (j.getObjValAs? String "guild_id").toOption
          return { id := channelId, name, guildId })
    | 401 => return .error "Discord rejected the bot token (401). Check `token` in the \
        credentials file."
    | 403 => return .error s!"the bot cannot see channel {channelId} (403). Invite it to the \
        server and give it the View Channel permission there."
    | 404 => return .error s!"channel {channelId} does not exist (404). Check `channel_id` in \
        the credentials file."
    | code => return .error s!"looking up channel {channelId} failed ({code}): {bodyText resp}"

/-- Post `content` to a channel. Mentions render as names but ping nobody.
Retries a few times when Discord rate-limits the request (429). -/
partial def postMessage (token channelId content : String) (attempt : Nat := 0) :
    IO (Except String Unit) := do
  let body := Json.mkObj [
    ("content", content),
    ("allowed_mentions", Json.mkObj [("parse", Json.arr #["everyone"])])]
  let req := (Request.post channelsUri).segment channelId |>.segment "messages" |>.json body
  match ← send req token with
  | .error e => return .error e
  | .ok resp =>
    match resp.statusCode with
    | 200 | 201 => return .ok ()
    | 429 =>
        if attempt ≥ 3 then return .error "rate-limited by Discord; giving up on this message"
        let seconds := ((Json.parse (bodyText resp)).bind (·.getObjValAs? Float "retry_after"))
          |>.toOption.getD 1.0
        let ms := min 60000 ((seconds * 1000).ceil.toUInt64.toNat + 50)
        Log.warn s!"rate-limited; retrying in {ms} ms"
        IO.sleep ms.toUInt32
        postMessage token channelId content (attempt + 1)
    | 403 => return .error s!"the bot may not post in channel {channelId} (403). Give it the \
        Send Messages permission there."
    | code => return .error s!"posting failed ({code}): {bodyText resp}"

end Stew.Rest
