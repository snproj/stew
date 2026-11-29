import Lake

open Lake DSL

package stew where
  version := v!"0.1.0"
  description := "A Discord bot that announces when someone joins a voice channel"

require Cli from git "https://github.com/leanprover/lean4-cli" @ "v4.36.0"
require leanhttp from git "https://github.com/theoriclabs/leanhttp" @ "v0.8.0"
require L4YAML from git "https://github.com/nasa-jpl/L4YAML" @ "d5cf364dd623863b4c4ccae06bb6753e2c12df72"

/-- leanhttp `dlopen`s libcurl at run time. Ubuntu 24.04's libcurl has no
WebSocket support, so executables carry an rpath to the private copy that
`scripts/build-curl.sh` installs in `vendor/curl/lib`; without it they fall
back to the system library. `$ORIGIN` is `.lake/build/bin`. -/
def curlRpath : Array String := #["-Wl,-rpath,$ORIGIN/../../../vendor/curl/lib"]

@[default_target]
lean_lib Stew where
  -- L4YAML uses Lean's module system and Lake warns about importers that do not.
  allowNonModules := true

@[default_target]
lean_exe stew where
  root := `Main
  moreLinkArgs := curlRpath

/-- Scenario tests for the pure core (no network). -/
lean_exe stew_tests where
  srcDir := "tests"
  root := `TestMain

/-- Live check against Discord's gateway that needs no bot token. -/
lean_exe gateway_smoke where
  srcDir := "tests"
  root := `GatewaySmoke
  moreLinkArgs := curlRpath
