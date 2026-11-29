import L4YAML

namespace Stew.Credentials

structure Credentials where
  token : String
  channel_id : String
  deriving Repr, L4YAML.Schema.FromYaml, L4YAML.Schema.ToYaml

def load (s : String) : Except L4YAML.YamlError Credentials :=
  L4YAML.parseAs Credentials s

end Stew.Credentials
