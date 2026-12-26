require "json"

module Krikri
  # Ansible's INTERPRETER_PYTHON_FALLBACK default (ansible-core 2.21.6's
  # config/base.yml), in its own order. Ansible's interpreter discovery
  # runs `command -v <name>` over this list through the connection's
  # /bin/sh and hands the module the FIRST hit, so a Ubuntu 22.04 target
  # discovers the VERSIONED /usr/bin/python3.10, not whatever its bare
  # `python3` resolves to; and `python3.14` ranks before
  # `/usr/bin/python3`, which on a Debian box resolves to
  # /usr/bin/python3.13 rather than the /usr/bin/python3 symlink a bare
  # `python3` probe would find.
  #
  # This one constant serves every consumer: the facts gatherer's
  # discovery and python_lib_gate's gates. It used to live twice (once
  # per file) and the two copies drifted, carrying ansible-core
  # 2.19.11's list after the parity target moved to 2.21.6 - a target
  # whose only interpreter was python3.14 fell through to the
  # /usr/bin/python3 fallback and rc-127ed when that was missing too,
  # and the "No python interpreters found ... (tried [...])" warning
  # enumerated the stale list (issue #3410).
  INTERPRETER_FALLBACK = [
    "python3.14", "python3.13", "python3.12", "python3.11", "python3.10",
    "python3.9", "/usr/bin/python3", "python3",
  ]

  # Whether an INTERPRETER_PYTHON value asks for discovery rather than naming
  # a path. ansible-core 2.21.6 has only the bare `auto` and `auto_silent`
  # modes (the auto_legacy* modes were removed and are treated as ordinary
  # interpreter names, so they fail as missing paths), and an empty value
  # behaves like auto.
  def self.python_interpreter_discovery_mode?(value : String) : Bool
    value.empty? || value == "auto" || value == "auto_silent"
  end

  # The `auto_silent` discovery mode suppresses the interpreter-discovery
  # warning; every other value (including empty/auto) warns.
  def self.python_interpreter_silent?(value : String?) : Bool
    value == "auto_silent"
  end
end
