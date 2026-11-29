import Std.Data.HashMap

/-!
# Voice-channel tracking

Discord sends a `VOICE_STATE_UPDATE` event whenever *anything* about a user's
voice state changes: joining, leaving, switching channels, but also muting,
deafening, turning a camera on, starting a stream, and so on. The event only
says where the user is *now*, so to notice a join we must remember where
everyone was before. This module is that memory, and it is pure: no I/O, so
its behaviour can be stated and proven in `Stew.Proofs`.
-/

namespace Stew.Voice

/-- Discord IDs ("snowflakes") arrive in JSON as decimal strings. -/
abbrev Snowflake := String

/-- A user within one server ("guild" in Discord's API). Discord reports voice
state separately for each server, so the tracker is keyed by both: an event from
one server must not overwrite what is known about the same user in another. -/
structure Member where
  guild : Snowflake
  user : Snowflake
  deriving DecidableEq, Hashable

/-- One entry of a server snapshot: `user` is in voice channel `channel`. The
server is not repeated here, because a snapshot covers a single server. -/
structure VoiceState where
  user : Snowflake
  channel : Snowflake
  deriving Repr

/-- Which voice channel each member is in. Members who are not in a voice
channel have no entry. -/
abbrev Tracker := Std.HashMap Member Snowflake

/-- How a member's voice channel changed between two consecutive states. -/
inductive Change where
  /-- Same channel (or still none): a mute, deafen, camera or stream toggle. -/
  | same
  | joined (channel : Snowflake)
  | moved (fromChannel toChannel : Snowflake)
  | left (channel : Snowflake)
  deriving Repr, DecidableEq

/-- Compare where a member was with where they are now. -/
def classify : Option Snowflake → Option Snowflake → Change
  | none, none => .same
  | none, some c => .joined c
  | some c, none => .left c
  | some a, some b => if a = b then .same else .moved a b

/-- Remember a member's current channel (`none` = not in voice). -/
def record (t : Tracker) (m : Member) : Option Snowflake → Tracker
  | none => t.erase m
  | some c => t.insert m c

/-- Process one voice-state update: the new tracker and what changed. -/
def update (t : Tracker) (m : Member) (now : Option Snowflake) : Tracker × Change :=
  (record t m now, classify t[m]? now)

/-- Replace everything known about `guild` with a snapshot of who is in which
channel, as delivered in `GUILD_CREATE` when the bot connects.
People already in voice are recorded silently, so they are not announced. -/
def resetGuild (t : Tracker) (guild : Snowflake) (states : List VoiceState) : Tracker :=
  let others := t.filter fun m _ => m.guild != guild
  states.foldl (fun acc s => acc.insert { guild, user := s.user } s.channel) others

end Stew.Voice
