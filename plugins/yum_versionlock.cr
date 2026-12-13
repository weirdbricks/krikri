#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/run_command_failure"
require "../src/krikri/py_dump"

module Krikri
  # yum_versionlock plugin - locks/unlocks package versions via the
  # `yum versionlock` plugin (the yum-plugin-versionlock package).
  # Compatible with Ansible's community.general.yum_versionlock module
  # which is deliberately simpler than its dnf_versionlock sibling: no
  # NEVRA resolution through repoquery, no raw:/excluded:/clean - just
  # add/delete on the yum locklist.
  #
  # Parameters:
  #   name: list (or comma-separated string) of package name specs
  #   state: present (default) / absent
  class YumVersionlockError < Exception
  end

  # A yum invocation the kernel refused to execute (a text file with the
  # exec bit but no shebang, say). Python's Popen fails it as an OSError
  # with its errno; Crystal's argv spawn falls back to /bin/sh on ENOEXEC
  # instead, so run_yum checks the exec up front to reproduce real's
  # "Error executing command." fail_json.
  class YumVersionlockExecFailed < Exception
    getter exe : String
    getter errno : Int32
    getter command_line : String

    def initialize(@exe : String, @errno : Int32, @command_line : String)
      super(PluginHelpers::RunCommandFailure.exception_text(@exe, @errno))
    end
  end

  class YumVersionlockPlugin < BasePlugin
    # Resolved by check_preconditions the way AnsibleModule's
    # get_bin_path("yum", required=True) does - the module process's PATH
    # first, then /sbin, /usr/sbin, /usr/local/sbin - and not pinned to
    # /usr/bin/yum: a yum installed only in /usr/local/bin still runs the
    # module on real ansible (live-verified against 2.21.6, issue #1712).
    @yum_bin : String = ""

    # The Ansible module matches each locklist entry against two NEVRA
    # shapes - yum's epoch-prefixed "1:name-version-release.arch" first,
    # then dnf's "name-1:version-release.arch" (on DNF-based distros yum
    # is a symlink to dnf, whose versionlock writes the other order).
    # Release and arch are both greedy (.+, not [^.]+): Fedora-family
    # releases contain dots themselves, so only the final dot separates
    # release from arch - same pattern as the upstream module's own
    # NEVRA_RE_YUM/NEVRA_RE_DNF.
    NEVRA_RE_YUM = /^(?<exclude>!)?(?<epoch>\d+):(?<name>.+)-(?<version>.+)-(?<release>.+)\.(?<arch>.+)$/
    NEVRA_RE_DNF = /^(?<exclude>!)?(?<name>.+)-(?<epoch>\d+):(?<version>.+)-(?<release>.+)\.(?<arch>.+)$/

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      # AnsibleModule validates required/choices at construction,
      # BEFORE the module resolves the yum binary or runs any command -
      # so an invalid invocation fails with the argument-spec message
      # even on a host without yum (real order: arg-spec validation ->
      # get_bin_path("yum", required) -> `yum versionlock list`).
      unless @params["name"]? || explicit_null_param?("name")
        return PluginResult.new(changed: false, failed: true,
          msg: "missing required arguments: name")
      end

      if error = name_type_error
        return PluginResult.new(changed: false, failed: true,
          msg: "argument 'name' is of type #{error[0]} and we were unable to convert to list: <class '#{error[1]}'> cannot be converted to a list")
      end

      state = validation_state
      unless ["present", "absent"].includes?(state)
        return PluginResult.new(changed: false, failed: true,
          msg: "value of state must be one of: present, absent, got: #{state}")
      end

      precondition_error = check_preconditions
      return precondition_error if precondition_error

      packages = parse_names
      check_mode = true?(@params["_ansible_check_mode"]?)

      locklist = get_versionlock_packages

      # The Ansible module only shells out for the specs that would actually
      # change the locklist - under `present` a spec any locklist entry
      # already matches is skipped, under `absent` only matched specs go
      # to `yum versionlock delete`. Matching happens against the raw
      # `yum versionlock list` output split on whitespace; non-NEVRA
      # tokens (banner lines etc.) simply never match.
      packages_list = packages.select do |single_pkg|
        matched = locklist.any? { |entry| entry_matches(entry, single_pkg) }
        state == "present" ? !matched : matched
      end

      changed = !packages_list.empty?
      ensure_state(packages_list, state == "present" ? "add" : "delete") if changed && !check_mode

      # Ansible module exit: exit_json(changed=changed, meta={"packages":
      # packages, "state": state}) - the REQUESTED specs (not just the
      # changed ones) and the resolved state come back under a top-level
      # "meta" key. (The module's own RETURN docs claim a top-level
      # "packages"; the code is the behavior that matters.)
      PluginResult.new(changed: changed, failed: false,
        meta: {"packages" => packages, "state" => state})
    rescue e : YumVersionlockExecFailed
      PluginHelpers::RunCommandFailure.exec_failure(e.exe, e.errno, e.command_line)
    rescue e : YumVersionlockError
      PluginResult.new(changed: false, failed: true, msg: e.message || "yum versionlock command failed")
    end

    # check_type_str for the `state` option (type str, default present):
    # a native scalar renders Python str(), an explicit null becomes ""
    # (the default does NOT apply), an absent option defaults.
    private def validation_state : String
      if native = non_string_param("state")
        return state_element(native)
      end
      return "" if explicit_null_param?("state")
      @params["state"]? || "present"
    end

    # check_type_list's refusal: only a dict or None value cannot become
    # a list - every other shape converts (see parse_names).
    private def name_type_error : {String, String}?
      return {"NoneType", "NoneType"} if explicit_null_param?("name")
      if native = non_string_param("name")
        case native.raw
        when Hash then return {"dict", "dict"}
        when Nil  then return {"NoneType", "NoneType"}
        end
      end
      nil
    end

    private def check_preconditions : PluginResult?
      if resolved = find_required_binary("yum")
        @yum_bin = resolved
        return nil
      end
      PluginResult.new(changed: false, failed: true,
        msg: PluginHelpers::GetBinPath.missing_executable_error("yum", @bin_searched_paths))
    end

    # Mirrors the Ansible module's C(get_versionlock_packages): rc 0 returns
    # stdout; the yum-plugin-versionlock-not-installed case is rc 1 with
    # "No such command:" on stderr (upstream's match is the mid-word
    # "o such command:" - kept verbatim); anything else fails with
    # stderr + stdout concatenated, no separator.
    private def get_versionlock_packages : Array(String)
      result = run_yum(["versionlock", "list"])
      return result[:output].split if result[:rc] == 0
      if result[:rc] == 1 && result[:errout].includes?("o such command:")
        raise YumVersionlockError.new("Error: Please install rpm package yum-plugin-versionlock : #{result[:errout]}#{result[:output]}")
      end
      raise YumVersionlockError.new("Error: #{result[:errout]}#{result[:output]}")
    end

    # Mirrors the Ansible module's C(ensure_state): one `-q` invocation for
    # all specs; stdout carrying "No package found for" fails even with
    # rc 0 - yum reports a spec it could not resolve that way and exits
    # successfully (checked BEFORE the rc, as upstream does).
    private def ensure_state(packages_list : Array(String), command : String) : Nil
      result = run_yum(["-q", "versionlock", command] + packages_list)
      raise YumVersionlockError.new(result[:output]) if result[:output].includes?("No package found for")
      unless result[:rc] == 0
        raise YumVersionlockError.new("Error: #{result[:errout]}#{result[:output]}")
      end
    end

    # The Ansible module's module-level C(match): a locklist entry matches a
    # requested spec when its parsed package name fnmatches the spec
    # (wildcard specs like "httpd-*" work) OR the entry stripped of its
    # trailing ".*" wildcard equals the spec verbatim. Entries that are
    # not NEVRA-shaped never match - even verbatim ones. Python's fnmatch
    # never raises on a malformed class (an unclosed `[` is a literal),
    # while Crystal's File.match? raises "unterminated character set" -
    # a spec like "[3]" (a converted container element) must simply not
    # match, not crash the module.
    private def entry_matches(entry : String, spec : String) : Bool
      m = NEVRA_RE_YUM.match(entry) || NEVRA_RE_DNF.match(entry)
      return false unless m
      return true if fnmatch?(m["name"], spec)
      entry.rstrip(".*") == spec
    end

    # Python fnmatch.fnmatchcase semantics (posix, case-sensitive): only
    # `*`, `?`, and `[seq]` (with `[!seq]` negation) are special; every
    # other character is literal. fnmatch.translate wraps the pattern in
    # `(?s:...)\Z`, so `*` spans newlines and the whole string must match.
    private def fnmatch?(value : String, pattern : String) : Bool
      /(?s:\A#{fnmatch_to_regex(pattern)}\z)/.matches?(value)
    end

    private def fnmatch_to_regex(pattern : String) : String
      String.build do |io|
        i = 0
        while i < pattern.size
          case pattern[i]
          when '*'
            io << ".*"
            i += 1
          when '?'
            io << "."
            i += 1
          when '['
            close = pattern.index(']', i + 1)
            if close && close > i + 1
              inner = pattern[(i + 1)...close]
              negated = inner.starts_with?('!')
              body = negated ? inner[1..] : inner
              io << (negated ? "[^" : "[")
              io << body.gsub("\\") { |match| "\\#{match}" }
              io << "]"
              i = close + 1
            else
              io << "\\["
              i += 1
            end
          else
            io << Regex.escape(pattern[i].to_s)
            i += 1
          end
        end
      end
    end

    # run_command expansion: every argv element (the binary included)
    # goes through os.path.expanduser/os.path.expandvars() before the
    # exec - a spec like `~/pkg` or `$VAR/pkg` reaches yum expanded while
    # the meta packages keep the unexpanded text (live-verified vs
    # 2.21.6, same as dnf_versionlock's run_dnf_bin). An exec the kernel
    # refuses (ENOEXEC) fails before anything runs.
    private def run_yum(args : Array(String)) : {output: String, errout: String, rc: Int32}
      exe = expand_tilde(expand_dollar_vars(@yum_bin))
      expanded = args.map { |arg| expand_tilde(expand_dollar_vars(arg)) }
      command_line = PluginHelpers::RunCommandFailure.clean_args([exe] + expanded)

      if failure = PluginHelpers::RunCommandFailure.exec_check(exe)
        raise YumVersionlockExecFailed.new(exe, failure[0], command_line)
      end

      output = IO::Memory.new
      errout = IO::Memory.new
      rc = Process.run(exe, expanded, output: output, error: errout).exit_code
      {output: output.to_s, errout: errout.to_s, rc: rc}
    end

    # AnsibleModule's `name` argument_spec: type=list, elements=str.
    # check_type_list: a list keeps its members (each through
    # check_type_str), a bool/int/float becomes [str(value)], and a plain
    # string is comma-split with NO whitespace trimming - an explicit ""
    # becomes [""] (so real runs `yum versionlock add ""`), never [].
    # The wire facts that carry the native shape: #non_string_param (a
    # whole-value scalar/container literal - the parser seam marks
    # yum_versionlock's container name/state there, and the executor's
    # whole-span structural evaluation rides a templated list the same
    # way), #non_string_member_list (a comma-joined list carrying marked
    # non-string members). A literal JSON-looking STRING stays one spec,
    # never a parsed list.
    private def parse_names : Array(String)
      if members = non_string_member_list("name")
        return members.map { |member| name_element(member) }
      end

      if native = non_string_param("name")
        case raw = native.raw
        when Array
          return raw.map { |element| name_element(element.as(JSON::Any)) }
        when String
          return raw.split(",")
        else
          return [name_element(native)]
        end
      end

      raw = @params["name"]?
      return [] of String unless raw
      raw.split(",")
    end

    # check_type_str for one elements="str" member (and for the str-typed
    # `state`): None becomes the empty string, bools Python's True/False
    # spelling, a container keeps Python's repr (real hands yum
    # "{'a': 'b'}", not JSON).
    private def name_element(value : JSON::Any) : String
      case raw = value.raw
      when String      then raw
      when Nil         then ""
      when Bool        then raw ? "True" : "False"
      when Int64       then raw.to_s
      when Float64     then python_float_str(raw)
      when Hash, Array then python_repr(raw)
      else                  raw.to_s
      end
    end

    # Python str(float) == repr(float) (PyDump's, which strips Crystal's
    # ".0" mantissa and zero-pads the exponent) - except its NaN/Inf
    # spellings are repr's, where str() wants the lowercase forms.
    private def python_float_str(raw : Float64) : String
      return "inf" if raw.infinite? == 1
      return "-inf" if raw.infinite? == -1
      return "nan" if raw.nan?
      PyDump.py_float_repr(raw)
    end

    private def python_repr(raw) : String
      case raw
      when JSON::Any
        python_repr(raw.raw)
      when String
        "'" + raw.gsub('\\', "\\\\").gsub('\'', "\\'") + "'"
      when Nil     then "None"
      when Bool    then raw ? "True" : "False"
      when Float64 then python_float_str(raw)
      when Hash
        "{" + raw.map { |key, entry| "#{python_repr(key)}: #{python_repr(entry)}" }.join(", ") + "}"
      when Array
        "[" + raw.map { |entry| python_repr(entry) }.join(", ") + "]"
      else raw.to_s
      end
    end

    private def state_element(value : JSON::Any) : String
      name_element(value)
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::YumVersionlockPlugin.new(config)
plugin.run
