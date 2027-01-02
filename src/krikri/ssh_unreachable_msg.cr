# The ssh transport-failure wrapper an unreachable msg carries, shared by
require "./ssm_unreachable_msg"
require "./ansible_config"

# PluginManager (which books the transport failure) and the TaskExecutor's
# display/loop paths (which recompose it). Own leaf file for the same
# require-cycle reason become_messages.cr is one.
module Krikri
  module SSHUnreachableMsg
    # Ansible's ssh connection plugin leads a 255 exit's msg with one of two
    # wrappers, chosen by whether the failing exec carried pipelined stdin:
    # under pipelining the module payload rides exec_command's in_data, so
    # ssh.py's _bare_run raises 'Data could not be sent to remote host
    # "<host>". Make sure this host can be reached over ssh: <stderr>'
    # (host = the connection host), while every exec without stdin -
    # interpreter discovery, tmpdir creation, the task-end tmpdir cleanup -
    # falls to _handle_error's plain 'Failed to connect to the host via ssh:
    # <stderr>' (live-verified vs 2.21.5: an unreachable task shows the Data
    # lead only when pipelining lets the module exec be the host's FIRST ssh
    # usage, e.g. the implicit localhost or an explicit
    # ansible_python_interpreter; a host that still needs interpreter
    # discovery fails there first and keeps the plain lead). This engine's
    # upload-then-exec dispatch stands in for the module exec, so the
    # caller's pipelining setting picks the lead.
    #
    # Trailing whitespace is trimmed off the composed msg the way
    # ansible does it: the task error carries `str(value).rstrip()`
    # (_internal/_task.py), and with no ssh detail to embed - a silent 255
    # death - ansible-playbook's msg ends `... can be reached over ssh:`
    # with no trailing space (live-verified vs 2.21.6).
    def self.unreachable_msg(detail : String, pipelining : Bool, connection_host : String) : String
      # SSM composes its own actionable, "SSM "-prefixed line; wrapping it in
      # ssh's wording would misreport the transport. The Windows guard is
      # likewise an SSM-side refusal (it never dialled ssh), so it keeps
      # its own text instead of the "Make sure this host can be reached
      # over ssh" lead.
      return detail if SsmUnreachableMsg.unreachable_text?(detail) || SsmUnreachableMsg.windows_text?(detail)
      # A caller may hand an already-worded transfer failure ("Failed to
      # connect to the host via scp: ...", from ssh.py's
      # _file_transport_command for exit 255): its method word is scp, not
      # ssh, and wrapping it again would double the lead (issue #3595).
      return detail if detail.starts_with?("Failed to connect to the host via ")

      if pipelining
        %(Data could not be sent to remote host "#{connection_host}". Make sure this host can be reached over ssh: #{detail})
      else
        "Failed to connect to the host via ssh: #{detail}"
      end.rstrip
    end

    # Convenience form for the sites that hold the host and a vars context:
    # the connection host ansible embeds is its own (ansible_ssh_host,
    # then ansible_host, then the inventory name - Host#connection_host),
    # and pipelining resolves from the context with the env fallback below.
    def self.unreachable_msg(detail : String, vars : Hash(String, JSON::Any)?, host : Host) : String
      unreachable_msg(detail, pipelining_enabled?(vars), host.connection_host)
    end

    # The pipelining option's resolution, abbreviated to the layers this
    # engine models: the ansible_pipelining / ansible_ssh_pipelining vars
    # (ansible's highest-precedence layer) then the ANSIBLE_PIPELINING /
    # ANSIBLE_SSH_PIPELINING env vars, each parsed with ansible's boolean()
    # forms. An unparseable value leaves that layer unset - ansible would
    # fail the config load instead, but no other krikri behavior hangs on
    # the option, so guessing false beats crashing.
    def self.pipelining_enabled?(vars : Hash(String, JSON::Any)? = nil) : Bool
      if vars
        {"ansible_pipelining", "ansible_ssh_pipelining"}.each do |name|
          if raw = vars[name]?
            value = ansible_boolean?(raw)
            return value unless value.nil?
          end
        end
      end
      if raw = ENV["ANSIBLE_SSH_PIPELINING"]?
        value = ansible_boolean?(JSON::Any.new(raw))
        return value unless value.nil?
      end
      if raw = ENV["ANSIBLE_PIPELINING"]?
        value = ansible_boolean?(JSON::Any.new(raw))
        return value unless value.nil?
      end
      if config = AnsibleConfig.pipelining
        return config
      end
      false
    end

    # convert_bool.boolean()'s accepted forms over a config value; nil for
    # anything else so the caller falls through to the next layer.
    private def self.ansible_boolean?(raw : JSON::Any) : Bool?
      case value = raw.raw
      when Bool   then value
      when Int    then value == 1 ? true : value == 0 ? false : nil
      when String then ansible_boolean_string?(value)
      end
    end

    private def self.ansible_boolean_string?(value : String) : Bool?
      case value.strip.downcase
      when "y", "yes", "on", "1", "true", "t"  then true
      when "n", "no", "off", "0", "false", "f" then false
      end
    end
  end
end
