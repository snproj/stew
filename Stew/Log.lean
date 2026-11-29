import Std.Time

namespace Stew.Log

private def line (level msg : String) : IO Unit := do
  let now ← Std.Time.PlainDateTime.now
  let out ← IO.getStdout
  out.putStrLn s!"{now.format "uuuu-MM-dd HH:mm:ss"} {level} {msg}"
  out.flush

def info (msg : String) : IO Unit := line "INFO " msg
def warn (msg : String) : IO Unit := line "WARN " msg
def error (msg : String) : IO Unit := line "ERROR" msg

end Stew.Log
