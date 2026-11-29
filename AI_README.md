# stew

A Discord bot, written in Lean 4, that posts a message in a text channel
whenever someone joins a voice channel in that server:

> 🔊 **@everyone** **@alice** joined **🔊 General**

It also announces switching to another voice channel ("moved to"). It ignores
leaving, mute/deafen/camera/stream toggles, bots, and other servers. Names are
shown as mentions, but mentions are disabled on the message, so nobody gets
pinged.

The decision logic is proven correct in Lean (see [What is verified](#what-is-verified)).

## Requirements

- Lean 4.36.0 (installed through `elan`; `lean-toolchain` selects it)
- `sudo apt install libcurl4-openssl-dev libssl-dev`, plus `gcc`, `make`, `gpg`
- A libcurl **with WebSocket support**. Ubuntu 24.04's libcurl 8.5.0 lacks it,
  so build a private copy once (into `vendor/curl`, nothing system-wide):

  ```sh
  ./scripts/build-curl.sh
  ```

  The script downloads curl 8.23.0, checks its GPG signature against curl's
  release key, and builds it. The bot's executables look in `vendor/curl/lib`
  first (via an rpath); set `LEANHTTP_LIB=/path/to/libcurl.so.4` to use a
  different one.

## Set up the bot in Discord

1. Go to <https://discord.com/developers/applications>, click **New
   Application**, open **Bot** and click **Reset Token**. That is the `token`
   for the [credentials file](#credentials-file). Keep it secret: anyone
   holding it controls the bot. No privileged intents are needed.
2. Invite the bot to your server by opening this URL, with your
   application's ID from **General Information**:

   ```
   https://discord.com/oauth2/authorize?client_id=1576602928901267616&scope=bot&permissions=3072
   ```

   `3072` = View Channels (1024) + Send Messages (2048).
3. In Discord, turn on **Settings → Advanced → Developer Mode**, then
   right-click the text channel for announcements and **Copy Channel ID**.
   That is the `channel_id`. The bot watches that channel's server.

## Credentials file

Create `credentials.yaml` in the project folder:

```yaml
token: "your-bot-token"
channel_id: "1234567890123456789"
```

Keep the quotes: an unquoted ID is read as a number and rejected. The file holds
the bot token, so keep it private (`chmod 600 credentials.yaml`). It is listed
in `.gitignore`.

## Build and run

```sh
lake build                    # builds everything and checks the proofs
lake exe stew_tests           # offline scenario tests
lake exe gateway_smoke        # live check against Discord; no token needed

lake exe stew                 # reads credentials.yaml in the current folder
lake exe stew -c other.yaml   # or --credentialsFilename other.yaml
lake exe stew --help
```

`gateway_smoke` connects to Discord, receives the gateway's Hello, gets a
heartbeat acknowledged, and checks that a fake token is refused with close code
4004. It exits with 3 (skipped) if the loaded libcurl has no WebSocket support.

The bot logs to standard output, reconnects (resuming the session, so events
during short outages are replayed) and backs off up to a minute while
Discord is unreachable. It exits at start-up if the credentials file is missing
or invalid, or if the token, the channel ID or the bot's access to that channel
is wrong, and later only if Discord closes the connection with a code that
retrying cannot fix (such as an invalid token).
A failed post (for example, a missing Send Messages permission) is logged and
the bot keeps running.

## Layout

| File | Role | Pure? |
| --- | --- | --- |
| `Stew/Voice.lean` | Who is in which voice channel; what changed | yes |
| `Stew/Core.lean` | `step`: given an event, should we announce? | yes |
| `Stew/Heartbeat.lean` | The heartbeat schedule and dead-connection rule | yes |
| `Stew/Protocol.lean` | Gateway JSON in and out, intents, close codes | yes |
| `Stew/Proofs.lean` | 21 theorems about the four files above | — |
| `Stew/Gateway.lean` | The WebSocket session loop and reconnects | no (I/O) |
| `Stew/Rest.lean` | HTTPS: look up the channel, post messages | no (I/O) |
| `Stew/Credentials.lean` | Parse the token and channel ID from YAML | yes |
| `Main.lean` | Command-line flags, reading the credentials file, start-up checks, the poster thread | no (I/O) |
| `tests/` | Scenario tests and the live smoke test | — |

## What is verified

- **Proven** (checked by Lean's kernel on every `lake build`, about the exact
  definitions the bot runs): a notice is produced *exactly* when a human in
  the watched server enters a voice channel they were not already in; replays
  and mute toggles are silent; people already in voice at start-up are not
  announced; heartbeats are never early and never doubled without an ACK; a
  missed ACK triggers a reconnect; the bot stops only on Discord's
  non-retryable close codes. The proofs use only Lean's standard axioms
  (`propext`, `Quot.sound`, `Classical.choice`) and no `sorry`.
- **Tested, not proven**: decoding Discord's JSON and encoding the bot's
  payloads (`stew_tests`), and the network path end to end (`gateway_smoke`).
- **Trusted, not verified by this project**: the event loop in
  `Gateway.lean`, start-up in `Main.lean` and `Credentials.lean`, L4YAML (reads
  the credentials file), lean4-cli (reads the flags), leanhttp and leanws,
  libcurl, OpenSSL, the Lean compiler and runtime, the operating system, and
  Discord itself.

A longer, illustrated explanation of the protocol stack, the architecture and
the proofs: <https://claude.ai/artifact/MyNFzzuCFBrpHVe681BV2M> (private until
you share it).
