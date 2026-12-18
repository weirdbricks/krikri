require "json"
require "./ansible_config"

module Krikri
  # Ansible's shell-plugin resolution, as far as this engine can honour it.
  #
  # Real resolves `ansible_shell_type` verbatim against its shell plugin
  # FILENAMES (ansible/plugins/loader.py's get_shell_plugin, called from
  # ConnectionBase.__init__ for every connection a task makes). The lookup
  # is case-sensitive and has no alias table: only the shipped plugin
  # names resolve, so "bash"/"zsh"/"dash" fail even though sh.py lists
  # them in COMPATIBLE_SHELLS - that list is consulted only when no type
  # is given and an executable has to name the family. Live-verified
  # against ansible-core 2.21.6: `ansible_shell_type=bash` prints
  # "Could not find the shell plugin required (bash)."
  #
  # `ansible_shell_type` is still VALIDATED rather than selecting a
  # plugin: this engine's local transport execs its compiled plugin
  # binaries directly, and its SSH transport wraps low-level remote
  # commands with the configured shell executable (`sh`'s "/bin/sh"
  # default). Silently ignoring an unknown type reported `ok` for a
  # playbook real refuses before the module runs (issue #2879).
  module ShellTypeSetting
    # The one shell family this engine can stand behind. Real's default
    # (an unset or empty ansible_shell_type) resolves to this same value.
    SH = "sh"

    # Real's DEFAULT_EXECUTABLE default; `ansible_shell_executable`,
    # ANSIBLE_EXECUTABLE and [defaults] executable outrank it.
    DEFAULT_EXECUTABLE = "/bin/sh"

    # Every shell plugin name real's loader resolves. The other two are
    # Windows shells this engine ships no transport for (see
    # KNOWN_MISSING.md's "Linux shells only" decision), so they fail with
    # their own wording instead of being mistaken for a typo.
    RESOLVABLE = Set{SH, "cmd", "powershell"}

    NOT_FOUND_PREFIX   = "Could not find the shell plugin required ("
    UNSUPPORTED_PREFIX = "Task failed: the shell plugin '"

    # Real's own failure for a name no shell plugin has.
    def self.not_found_message(shell_type : String) : String
      "Task failed: #{NOT_FOUND_PREFIX}#{shell_type})."
    end

    # The failure a resolvable plugin gets here: real would find it, but
    # its command executor is a Windows one this engine does not have.
    def self.unsupported_message(shell_type : String) : String
      "#{UNSUPPORTED_PREFIX}#{shell_type}' cannot be executed by krikri-playbook " \
      "(Windows shells are not supported)"
    end

    # The task-failure message *value* (`ansible_shell_type`) must fail
    # with, or nil when it names the shell this engine runs. Real
    # stringifies the field (an int 5 becomes "5", verified 2.21.6) and
    # treats an empty/None value as its default-to-sh path, so both are
    # handled the same way.
    def self.refusal_message(value : JSON::Any?) : String?
      return nil unless value
      shell_type = value.as_s? || value.to_s
      return nil if shell_type.empty? || shell_type == SH
      return unsupported_message(shell_type) if RESOLVABLE.includes?(shell_type)
      not_found_message(shell_type)
    end

    # Whether *message* is one of the refusals above - the display layer
    # prints both in real's collapsed [ERROR] shape (the raised error has
    # no Origin of its own, so "Task failed." folds into the one line).
    def self.refusal_message?(message : String) : Bool
      message.starts_with?("Task failed: #{NOT_FOUND_PREFIX}") ||
        message.starts_with?(UNSUPPORTED_PREFIX)
    end

    # Real's C.DEFAULT_EXECUTABLE: env ANSIBLE_EXECUTABLE outranks the
    # [defaults] executable ini key, which outranks /bin/sh. Used whenever
    # a connection carries no explicit ansible_shell_executable.
    def self.default_executable : String
      ENV["ANSIBLE_EXECUTABLE"]?.presence ||
        AnsibleConfig.get("defaults", "executable").presence ||
        DEFAULT_EXECUTABLE
    end
  end
end
