#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/acl_command"

module Krikri
  # ansible.posix.acl - manages POSIX ACL entries on a file or
  # directory via getfacl(1)/setfacl(1). Behavior matched to the real Python
  # module - same parameter
  # handling (path/name alias, entry: shorthand vs entity/etype/
  # permissions, default: for directory default ACLs, recursive:,
  # follow:, recalculate_mask:, use_nfsv4_acls:), same command
  # construction, and same `setfacl --test` idempotency check (report
  # changed only when the would-be result line does not end in `*,*`).
  # See PluginHelpers::AclCommand for the split-out, spec-tested
  # command-construction half - every shape there is cross-checked
  # against real setfacl 2.3.2 output.
  class AclPlugin < BasePlugin
    ETYPES = %w[group mask other user]

    # Real's run_command(check_rc=True) failure registers the command, its
    # rc and both streams alongside the stderr text it uses as msg - in
    # this order (live-verified vs ansible-core 2.21.6, issue #2601).
    COMMAND_FAILURE_KEY_ORDER = %w[
      changed failed deprecations exception msg rc cmd stdout stderr
      stdout_lines stderr_lines
    ]

    # build_command resolves every getfacl/setfacl binary with
    # get_bin_path(required=True) BEFORE anything is spawned: on a host
    # without them the task fails with that lookup's wording and no
    # command output at all, which is what real prints.
    class MissingBinaryError < Exception
    end

    # A nonzero getfacl/setfacl exit: real fails through
    # run_command(check_rc=True), whose msg is the stderr text (rstripped)
    # and whose result also carries cmd/rc/stdout/stderr/stdout_lines/
    # stderr_lines.
    class CommandFailure < Exception
      getter argv : Array(String)
      getter rc : Int32
      getter stdout : String
      getter stderr : String

      def initialize(@argv : Array(String), result : NamedTuple(exit_code: Int32, stdout: String, stderr: String))
        @rc = result[:exit_code]
        @stdout = result[:stdout]
        @stderr = result[:stderr]
        super(@stderr)
      end
    end

    # get_bin_path(required=True): the resolved absolute path, or real's
    # "... in paths: ..." failure. The command real runs uses that absolute
    # path too, which is why a failed setfacl reports `/usr/bin/setfacl`
    # as its cmd here.
    private def required_binary(name : String) : String
      find_required_binary(name) || raise MissingBinaryError.new(missing_executable_message(name))
    end

    # build_command's binary resolution, in real's order: the get branch
    # starts from getfacl (its argv is built from it before the
    # nfs4_getfacl swap), so a host missing BOTH names reports getfacl.
    private def acl_command(mode : String, path : String, follow : Bool, default : Bool,
                            recursive : Bool, recalculate_mask : String,
                            use_nfsv4_acls : Bool, entry : String = "") : Array(String)
      binary = if mode == "get"
                 getfacl = required_binary("getfacl")
                 use_nfsv4_acls ? required_binary("nfs4_getfacl") : getfacl
               else
                 required_binary(use_nfsv4_acls ? "nfs4_setfacl" : "setfacl")
               end
      command = PluginHelpers::AclCommand.build_command(mode, path, follow, default, recursive,
        recalculate_mask, use_nfsv4_acls, entry)
      command[0] = binary
      command
    end

    # run_acl's check_rc=True semantics: a nonzero exit fails the task
    # (filesystem without ACL support, invalid entity, ...) - with real's
    # run_command result shape, not a synthesised message.
    private def run_acl_checked(cmd : Array(String)) : Array(String)
      result = remote_exec(cmd.map { |word| Process.quote(word) }.join(' '))
      raise CommandFailure.new(cmd, result) unless result[:exit_code] == 0
      PluginHelpers::AclCommand.filter_lines(result[:stdout])
    end

    # run_command's failure dict: msg is the rstripped stderr real uses,
    # and cmd is its shlex-quoted argv (see PluginHelpers::GetBinPath for
    # the absolute binary path it starts with).
    private def command_failure(ex : CommandFailure) : PluginResult
      stdout = ex.stdout
      stderr = ex.stderr
      PluginResult.new(
        changed: false,
        failed: true,
        msg: stderr.rstrip,
        include_empty_msg: true,
        key_order: COMMAND_FAILURE_KEY_ORDER,
        rc: ex.rc,
        cmd: ex.argv.map { |word| Shell.quote_arg(word) }.join(' '),
        stdout: stdout,
        stderr: stderr,
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(stdout),
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(stderr),
      )
    end

    # build_entry concatenates the permissions with the NFSv4 'tcy' type
    # suffix, so an unset permissions crashes the module with Python's own
    # TypeError - before any binary is probed or run.
    private def nfsv4_permissions_crash : PluginResult
      PluginResult.module_crash("unsupported operand type(s) for +: 'NoneType' and 'str'",
        include_detail: false)
    end

    # The Ansible module's state: absent apply deliberately swallows
    # errors (run_acl with check_rc=False) - the changed check already
    # ran, and a removal racing a concurrent change is not worth
    # failing the task over.
    private def run_acl_untested(cmd : Array(String)) : Nil
      remote_exec(cmd.map { |word| Process.quote(word) }.join(' '))
      nil
    end

    # acl_changed: rerun the would-be command with `--test` inserted
    # right after the binary name (Ansible module's exact insertion point,
    # so `-d`-bearing commands become `setfacl --test -d -m ...`).
    private def acl_changed?(command : Array(String), entry : String, use_nfsv4_acls : Bool) : Bool
      test_cmd = command.dup.insert(1, "--test")
      lines = run_acl_checked(test_cmd)
      PluginHelpers::AclCommand.changed?(lines, entry, use_nfsv4_acls)
    end

    def execute : PluginResult
      path = (@params["path"]? || @params["name"]?).try { |raw| expand_tilde(raw) }
      entry_param = @params["entry"]?
      entity = @params["entity"]? || ""
      etype = @params["etype"]?
      permissions = @params["permissions"]?
      state = @params["state"]? || "query"
      follow = true?(@params["follow"]?, default: true)
      default = true?(@params["default"]?)
      recursive = true?(@params["recursive"]? || @params["recurse"]?)
      recalculate_mask = @params["recalculate_mask"]? || "default"
      use_nfsv4_acls = true?(@params["use_nfsv4_acls"]?)
      check_mode = true?(@params["_ansible_check_mode"]?)

      return PluginResult.new(changed: false, failed: true, msg: "missing required argument: path") unless path

      # Ansible's argument_spec rejects an out-of-choices etype at
      # argument-validation time, before any state logic runs.
      if et = etype
        unless ETYPES.includes?(et)
          return PluginResult.new(changed: false, failed: true, msg: "value of etype must be one of: #{ETYPES.join(", ")}, got: #{et}")
        end
      end

      unless File.exists?(path)
        return PluginResult.new(changed: false, failed: true, msg: "Path not found or not accessible.")
      end

      if state == "query"
        if recursive
          return PluginResult.new(changed: false, failed: true, msg: "'recursive' MUST NOT be set when 'state=query'.")
        end
        if recalculate_mask == "mask" || recalculate_mask == "no_mask"
          return PluginResult.new(changed: false, failed: true, msg: "'recalculate_mask' MUST NOT be set to 'mask' or 'no_mask' when 'state=query'.")
        end
      end

      if entry_param.nil? || entry_param.empty?
        if state == "absent" && permissions && !permissions.empty? && !use_nfsv4_acls
          return PluginResult.new(changed: false, failed: true, msg: "'permissions' MUST NOT be set when 'state=absent'.")
        end
        if state == "absent" && entity.empty?
          return PluginResult.new(changed: false, failed: true, msg: "'entity' MUST be set when 'state=absent'.")
        end
        if (state == "present" || state == "absent") && etype.nil?
          return PluginResult.new(changed: false, failed: true, msg: "'etype' MUST be set when 'state=#{state}'.")
        end
      else
        # entry_param is a non-empty String in this branch (flow-narrowed
        # by the `nil? || empty?` condition above) - no not_nil! needed.
        if etype || !entity.empty? || permissions
          return PluginResult.new(changed: false, failed: true, msg: "'entry' MUST NOT be set when 'entity', 'etype' or 'permissions' are set.")
        end
        if state == "present" && ![2, 3].includes?(entry_param.count(':'))
          return PluginResult.new(changed: false, failed: true, msg: "'entry' MUST have 3 or 4 sections divided by ':' when 'state=present'.")
        end
        if state == "absent" && ![1, 2].includes?(entry_param.count(':'))
          return PluginResult.new(changed: false, failed: true, msg: "'entry' MUST have 2 or 3 sections divided by ':' when 'state=absent'.")
        end
        if state == "query"
          return PluginResult.new(changed: false, failed: true, msg: "'entry' MUST NOT be set when 'state=query'.")
        end

        d, etype, entity, permissions = PluginHelpers::AclCommand.split_entry(entry_param)
        default = d unless d.nil?
      end

      changed = false

      if state == "present"
        return nfsv4_permissions_crash if use_nfsv4_acls && permissions.nil?

        entry = PluginHelpers::AclCommand.build_entry(etype, entity, permissions, use_nfsv4_acls)
        command = acl_command("set", path, follow, default, recursive, recalculate_mask, use_nfsv4_acls, entry)
        changed = acl_changed?(command, entry, use_nfsv4_acls)
        run_acl_checked(command) if changed && !check_mode
        msg = "#{entry} is present"
      elsif state == "absent"
        return nfsv4_permissions_crash if use_nfsv4_acls && permissions.nil?

        entry = if use_nfsv4_acls
                  PluginHelpers::AclCommand.build_entry(etype, entity, permissions, use_nfsv4_acls)
                else
                  PluginHelpers::AclCommand.build_entry(etype, entity, nil, use_nfsv4_acls)
                end
        command = acl_command("rm", path, follow, default, recursive, recalculate_mask, use_nfsv4_acls, entry)
        changed = acl_changed?(command, entry, use_nfsv4_acls)
        run_acl_untested(command) if changed && !check_mode
        msg = "#{entry} is absent"
      else # query
        msg = "current acl"
      end

      acl = run_acl_checked(
        acl_command("get", path, follow, default, recursive, recalculate_mask, use_nfsv4_acls)
      )

      # Ansible.posix.acl: module.exit_json(changed=changed, msg=msg,
      # acl=acl) - live-verified against Ansible 2.19.11 via a registered
      # {{ r | to_json }} dump in the podman container (changed, unchanged,
      # query and check-mode runs all identical).
      PluginResult.new(changed: changed, failed: false, msg: msg, acl: acl, key_order: ["changed", "msg", "acl"])
    rescue ex : CommandFailure
      command_failure(ex)
    rescue ex : MissingBinaryError
      PluginResult.new(changed: false, failed: true, msg: ex.message || "")
    rescue ex : PluginHelpers::AclCommand::UnpackError
      # An unparseable entry string reaches real's `t, e, p = a` unpack,
      # and the module crashes - the controller then reports that as a
      # module crash, not a fail_json.
      PluginResult.module_crash(ex.message || "", include_detail: false)
    rescue ex : Exception
      PluginResult.new(changed: false, failed: true, msg: ex.message || "acl module error")
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::AclPlugin.new(config)
plugin.run
