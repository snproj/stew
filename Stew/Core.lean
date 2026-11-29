import Stew.Protocol

/-!
# The bot's decision logic

`step` is the whole answer to "should the bot say something?": given what it
knows and one gateway event, it returns what it knows next and, possibly, one
notice to post. It is pure, so `Stew.Proofs` can state exactly when a notice is
produced.
-/

namespace Stew

open Stew.Voice
open Stew.Protocol (Event)

/-- A message to post: `user` arrived in voice `channel`. -/
structure Notice where
  guild : Snowflake
  user : Snowflake
  channel : Snowflake
  /-- They came from another voice channel rather than from outside voice. -/
  moved : Bool
  displayName : String
  deriving Repr, DecidableEq, Inhabited

structure State where
  /-- The server whose voice channels are announced (that of the notice channel). -/
  watchGuild : Snowflake
  /-- The bot's own user ID, learned from `READY`. -/
  selfId : Option Snowflake := none
  tracker : Tracker := {}

/-- The notice for a change, if it is an arrival. Leaving is not announced. -/
def noticeFor (m : Member) (change : Change) (name : String) : Option Notice :=
  match change with
  | .joined c =>
      some { guild := m.guild, user := m.user, channel := c, moved := false, displayName := name }
  | .moved _ c =>
      some { guild := m.guild, user := m.user, channel := c, moved := true, displayName := name }
  | _ => none

/-- Whether arrivals of this user in this guild are announced at all. -/
def announces (s : State) (guild user : Snowflake) (isBot : Bool) : Bool :=
  guild == s.watchGuild && !isBot && s.selfId != some user

def step (s : State) : Event → State × Option Notice
  | .ready selfId _ _ => ({ s with selfId := some selfId }, none)
  | .guildSnapshot guild states => ({ s with tracker := resetGuild s.tracker guild states }, none)
  | .voiceState guild user channel isBot name =>
      let (tracker, change) := update s.tracker { guild, user } channel
      let notice :=
        if announces s guild user isBot then noticeFor { guild, user } change name else none
      ({ s with tracker }, notice)
  | .resumed | .other _ => (s, none)

/-- The text posted to Discord. `<@id>` and `<#id>` render as the user's and
channel's names; the message is sent with mentions disabled, so nobody is
pinged. -/
def Notice.text (n : Notice) : String :=
  if n.moved then s!"🔊 @everyone <@{n.user}> moved to <#{n.channel}>"
  else s!"🔊 @everyone <@{n.user}> joined <#{n.channel}>"

end Stew
