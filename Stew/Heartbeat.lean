/-!
# Heartbeat scheduling

Discord's gateway expects a heartbeat (opcode 1) every `heartbeat_interval`
milliseconds and answers each one with a heartbeat ACK (opcode 11). If a
heartbeat goes unacknowledged, the connection is probably dead even though
the socket looks open (a "zombie"), and the client should reconnect.

The schedule is a pure state machine driven by a monotonic clock in
milliseconds; the event loop calls `tick` after every receive and `ack` when an
ACK arrives. Its safety properties are proven in `Stew.Proofs`.
-/

namespace Stew

structure Heartbeat where
  /-- Milliseconds between heartbeats. -/
  interval : Nat
  /-- Monotonic time at which the next heartbeat is due. -/
  nextDue : Nat
  /-- A heartbeat has been sent and its ACK has not arrived yet. -/
  awaitingAck : Bool := false
  deriving Repr, DecidableEq

namespace Heartbeat

/-- What the event loop should do now. -/
inductive Action where
  | wait
  | send
  /-- The previous heartbeat was never acknowledged: drop the connection. -/
  | reconnect
  deriving Repr, DecidableEq

/-- Discord asks for the first heartbeat after `interval * jitter`, with a
random `jitter` in `[0, 1)`, so that clients restarting together spread out. -/
def start (interval now jitterMs : Nat) : Heartbeat :=
  { interval, nextDue := now + jitterMs }

/-- Advance the schedule to time `now`. -/
def tick (h : Heartbeat) (now : Nat) : Heartbeat × Action :=
  if now < h.nextDue then (h, .wait)
  else if h.awaitingAck then (h, .reconnect)
  else ({ h with nextDue := now + h.interval, awaitingAck := true }, .send)

/-- Record a heartbeat ACK from Discord. -/
def ack (h : Heartbeat) : Heartbeat := { h with awaitingAck := false }

end Heartbeat

end Stew
