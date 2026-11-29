import Stew.Core
import Stew.Heartbeat

/-!
# What is proven about the bot

Every theorem here is checked by Lean's kernel whenever the project builds,
and each one is about the same definitions the executable runs, not about a
separate model of them. The scope is the pure decision logic: voice tracking
(`Stew.Voice`), the announce decision (`Stew.step`), the heartbeat schedule
(`Stew.Heartbeat`) and two protocol tables (`Stew.Protocol`). The network
code, JSON decoding and the libraries underneath are *not* covered; see the
README for the full trust boundary.
-/

namespace Stew.Proofs

open Stew.Voice Stew.Protocol

/-! ## Voice tracking -/

/-- An update that leaves a member in the same channel is never a change.
This is why mute, deafen, camera and stream toggles stay silent. -/
theorem classify_self (c : Option Snowflake) : classify c c = .same := by
  cases c <;> simp [classify]

/-- After an update, the tracker knows exactly where the member is now. -/
theorem update_tracks (t : Tracker) (m : Member) (now : Option Snowflake) :
    (update t m now).1[m]? = now := by
  cases now <;> simp [update, record]

/-- An update about one member never changes what is known about another. -/
theorem update_frame (t : Tracker) {m m' : Member} (now : Option Snowflake) (h : m' ≠ m) :
    (update t m now).1[m']? = t[m']? := by
  cases now <;> simp [update, record, Std.HashMap.getElem?_erase, Std.HashMap.getElem?_insert,
    Ne.symm h]

/-- Receiving the same update twice (for example, replayed after a resume)
reports no change the second time. -/
theorem update_replay (t : Tracker) (m : Member) (now : Option Snowflake) :
    (update (update t m now).1 m now).2 = .same := by
  have htrack := update_tracks t m now
  simp only [update] at htrack ⊢
  rw [htrack]
  exact classify_self now

/-- A *join* is reported exactly when the member was not in voice and now is. -/
theorem update_joined_iff (t : Tracker) (m : Member) (now : Option Snowflake) (c : Snowflake) :
    (update t m now).2 = .joined c ↔ t[m]? = none ∧ now = some c := by
  simp only [update]
  cases t[m]? <;> cases now <;> simp [classify] <;> split <;> simp

/-- Inserting a list of snapshot entries: the last entry for a user wins,
and users not in the list keep their previous channel. -/
theorem foldl_insert_lookup (g u : Snowflake) (L : List VoiceState) (acc : Tracker) :
    (L.foldl (fun acc (s : VoiceState) => acc.insert ⟨g, s.user⟩ s.channel) acc)[Member.mk g u]? =
      ((L.reverse.find? (·.user == u)).map (·.channel)).or acc[Member.mk g u]? := by
  induction L generalizing acc with
  | nil => simp
  | cons p L ih =>
      rw [List.foldl_cons, ih, List.reverse_cons, List.find?_append]
      cases hfind : L.reverse.find? (·.user == u) with
      | some q => simp
      | none =>
          by_cases hp : p.user = u
          · simp [hp, List.find?]
          · have hne : (p.user == u) = false := by simp [hp]
            simp [hne, hp, List.find?, Std.HashMap.getElem?_insert]

/-- After a `GUILD_CREATE` snapshot, the bot's view of that server is exactly
the snapshot (whatever it believed before is discarded). -/
theorem resetGuild_lookup (t : Tracker) (g u : Snowflake) (states : List VoiceState) :
    (resetGuild t g states)[Member.mk g u]? =
      (states.reverse.find? (·.user == u)).map (·.channel) := by
  unfold resetGuild
  rw [foldl_insert_lookup]
  simp

/-! ## The announce decision -/

/-- **Soundness.** Every notice is about the watched server, a human (not a
bot, not the bot itself), the channel they are in now, and a real change of
channel. -/
theorem step_notice_sound (s : State) {g u : Snowflake} {ch : Option Snowflake} {b : Bool}
    {name : String} {n : Notice} (h : (step s (.voiceState g u ch b name)).2 = some n) :
    g = s.watchGuild ∧ b = false ∧ s.selfId ≠ some u ∧
      n.guild = g ∧ n.user = u ∧ ch = some n.channel ∧ s.tracker[Member.mk g u]? ≠ ch := by
  simp only [step, update] at h
  by_cases hann : announces s g u b = true
  · simp only [hann, ↓reduceIte] at h
    simp only [announces, Bool.and_eq_true, beq_iff_eq, Bool.not_eq_true', bne_iff_ne,
      ne_eq] at hann
    obtain ⟨⟨hg, hb⟩, hself⟩ := hann
    refine ⟨hg, hb, hself, ?_⟩
    cases hprev : s.tracker[Member.mk g u]? <;> cases ch <;> rw [hprev] at h
    · simp [classify, noticeFor] at h
    · simp only [classify, noticeFor, Option.some.injEq] at h
      subst h; simp
    · simp [classify, noticeFor] at h
    · rename_i a c
      by_cases hac : a = c
      · simp [classify, hac, noticeFor] at h
      · simp only [classify, hac, ↓reduceIte, noticeFor, Option.some.injEq] at h
        subst h; simp [hac]
  · simp [hann] at h

/-- **Completeness.** When a human in the watched server enters a voice
channel they were not already in, a notice for that channel is produced. -/
theorem step_notice_complete (s : State) {g u c : Snowflake} {name : String}
    (hg : g = s.watchGuild) (hself : s.selfId ≠ some u) (hnew : s.tracker[Member.mk g u]? ≠ some c) :
    ∃ n, (step s (.voiceState g u (some c) false name)).2 = some n ∧ n.channel = c ∧ n.user = u := by
  have hann : announces s g u false = true := by simp [announces, hg, hself]
  simp only [step, update, hann, ↓reduceIte]
  cases hprev : s.tracker[Member.mk g u]? with
  | none => exact ⟨_, rfl, rfl, rfl⟩
  | some a =>
      have hac : a ≠ c := fun h => hnew (by rw [hprev, h])
      simp [classify, hac, noticeFor]

/-- Only voice-state events can produce a notice; `READY`, `GUILD_CREATE`,
`RESUMED` and everything else are silent. -/
theorem step_notice_only_voice (s : State) (e : Event) (n : Notice)
    (h : (step s e).2 = some n) : ∃ g u ch b name, e = .voiceState g u ch b name := by
  cases e <;> simp [step] at h ⊢

/-- How `step` decides on a voice-state event, as one equation. -/
theorem step_voiceState (s : State) (g u : Snowflake) (ch : Option Snowflake) (b : Bool)
    (name : String) :
    (step s (.voiceState g u ch b name)).2 =
      if announces s g u b then noticeFor ⟨g, u⟩ (classify s.tracker[Member.mk g u]? ch) name else none :=
  rfl

/-- No duplicate announcements: the same voice event delivered twice in a row
produces at most one notice. -/
theorem step_replay_silent (s : State) (g u : Snowflake) (ch : Option Snowflake) (b : Bool)
    (name : String) :
    (step (step s (.voiceState g u ch b name)).1 (.voiceState g u ch b name)).2 = none := by
  rw [step_voiceState]
  have htrack : (step s (.voiceState g u ch b name)).1.tracker[Member.mk g u]? = ch :=
    update_tracks s.tracker ⟨g, u⟩ ch
  rw [htrack, classify_self]
  simp [noticeFor]

/-- People already in voice when the bot connects are not announced: if the
snapshot puts a member in channel `c`, a later update that still has them in
`c` (a mute, say) is silent. -/
theorem snapshot_then_same_silent (s : State) (g u c : Snowflake)
    (states : List VoiceState) (b : Bool) (name : String)
    (hsnap : (states.reverse.find? (·.user == u)).map (·.channel) = some c) :
    (step (step s (.guildSnapshot g states)).1 (.voiceState g u (some c) b name)).2 = none := by
  rw [step_voiceState]
  have htrack : (step s (.guildSnapshot g states)).1.tracker[Member.mk g u]? = some c := by
    show (resetGuild s.tracker g states)[Member.mk g u]? = some c
    rw [resetGuild_lookup, hsnap]
  rw [htrack, classify_self]
  simp [noticeFor]

/-! ## Heartbeat schedule -/

namespace HeartbeatProofs

open Stew.Heartbeat

/-- A heartbeat is never sent before it is due. -/
theorem send_not_early (h : Heartbeat) (now : Nat) (hs : (h.tick now).2 = .send) :
    h.nextDue ≤ now := by
  by_cases hlt : now < h.nextDue
  · simp [tick, hlt] at hs
  · omega

/-- A heartbeat is only sent once the previous one was acknowledged. -/
theorem send_requires_ack (h : Heartbeat) (now : Nat) (hs : (h.tick now).2 = .send) :
    h.awaitingAck = false := by
  by_cases hlt : now < h.nextDue
  · simp [tick, hlt] at hs
  · cases hack : h.awaitingAck
    · rfl
    · simp [tick, hlt, hack] at hs

/-- Never two heartbeats without an ACK in between: after a send, no later
tick sends again until `ack` is called. -/
theorem no_double_send (h : Heartbeat) (now now' : Nat) (hs : (h.tick now).2 = .send) :
    ((h.tick now).1.tick now').2 ≠ .send := by
  have hlt : ¬ now < h.nextDue := fun hlt => by simp [tick, hlt] at hs
  have hack : h.awaitingAck = false := send_requires_ack h now hs
  by_cases hlt' : now' < now + h.interval <;> simp [tick, hlt, hack, hlt']

/-- After a send, the next heartbeat is scheduled one interval later. -/
theorem send_reschedules (h : Heartbeat) (now : Nat) (hs : (h.tick now).2 = .send) :
    (h.tick now).1.nextDue = now + h.interval := by
  have hlt : ¬ now < h.nextDue := fun hlt => by simp [tick, hlt] at hs
  have hack : h.awaitingAck = false := send_requires_ack h now hs
  simp [tick, hlt, hack]

/-- The bot gives up on the connection exactly when a heartbeat is due and
the previous one was never acknowledged (Discord's "zombie" rule). -/
theorem reconnect_iff (h : Heartbeat) (now : Nat) :
    (h.tick now).2 = .reconnect ↔ h.nextDue ≤ now ∧ h.awaitingAck = true := by
  by_cases hlt : now < h.nextDue
  · have hnle : ¬ h.nextDue ≤ now := by omega
    simp [tick, hlt, hnle]
  · have hle : h.nextDue ≤ now := by omega
    cases hack : h.awaitingAck <;> simp [tick, hlt, hle, hack]

/-- Once a heartbeat is due, the schedule never just waits: it either sends
or reconnects, so heartbeats are not silently skipped. -/
theorem due_acts (h : Heartbeat) (now : Nat) (hdue : h.nextDue ≤ now) :
    (h.tick now).2 ≠ .wait := by
  have hlt : ¬ now < h.nextDue := by omega
  cases hack : h.awaitingAck <;> simp [tick, hlt, hack]

end HeartbeatProofs

/-! ## Protocol tables -/

/-- The bot asks for `GUILDS` (bit 0) and `GUILD_VOICE_STATES` (bit 7). -/
theorem intents_eq : intents = 129 := by decide

/-- The bot stops for good on exactly the close codes Discord documents as
not worth retrying (bad token, bad shard or sharding, bad version, bad or
disallowed intents), and reconnects on every other code. -/
theorem closeAction_fatal_iff (code : Nat) :
    (∃ r, closeAction code = .fatal r) ↔ code ∈ [4004, 4010, 4011, 4012, 4013, 4014] := by
  unfold closeAction
  split <;> simp_all

end Stew.Proofs
