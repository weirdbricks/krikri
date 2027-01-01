#!/usr/bin/env crystal
# containers.podman.podman_image - manages podman images (pull, build,
# push, remove, quadlet-file write).
#
# A port of containers.podman 1.17.0's podman_image.py - the release
# krikri's baked snapshot pins and every round installs (see the SPEC
# comment below). Two surfaces decide byte parity, and both are
# modelled call for call:
#
#   1. The AnsibleModule argument spec (required name, bool/dict type
#      conversion, state choices in declaration order,
#      username+password required-together, the auth_file/username and
#      auth_file/password mutual exclusions, unsupported top-level AND
#      build/push_args suboption keys, plus build/push_args' own bool,
#      choice and dict suboptions). Real runs all of it before the
#      podman executable probe, so it is the byte-comparable surface even
#      when no podman binary exists on the target.
#   2. The module body's podman invocations - in order and with the same
#      argv - because the module REPORTS them: the result carries
#      podman_actions (every full command line, unquoted) and image (the
#      `image ls --format json` list for a present() probe, the inspected
#      list for a build/push/pull result).
#
# Idempotency is the module's, not an approximation: find_image()
# (`podman image exists`) decides presence, a pull runs only when the
# image is absent, force: is set, or the Containerfile hash label moved,
# and changed comes from the before/after Digest comparison - so a
# `force: true` re-pull that lands on the same digest is NOT a change.
require "json"
require "digest/sha256"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/podman_image"

module Krikri
  class PodmanImagePlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # Ansible's argument_spec (containers.podman podman_image.py), name =>
    # aliases - as shipped in containers.podman 1.17.0, the release krikri's
    # baked snapshot pins and every round installs. Later releases added
    # pull_policy/retry/retry_delay and a platform option with an arch/platform
    # exclusion; modelling those made a task carrying them fail on the
    # exclusion before the pinned release's own first failure (issue #2186).
    SPEC = {
      "name"              => %w[],
      "arch"              => %w[],
      "tag"               => %w[],
      "pull"              => %w[],
      "pull_extra_args"   => %w[],
      "push"              => %w[],
      "path"              => %w[],
      "force"             => %w[],
      "state"             => %w[],
      "validate_certs"    => %w[tls_verify tlsverify],
      "executable"        => %w[],
      "auth_file"         => %w[authfile],
      "username"          => %w[],
      "password"          => %w[],
      "ca_cert_dir"       => %w[],
      "quadlet_dir"       => %w[],
      "quadlet_filename"  => %w[],
      "quadlet_file_mode" => %w[],
      "quadlet_options"   => %w[],
      "build"             => %w[build_args buildargs],
      "push_args"         => %w[],
    }
    # build/push_args declare suboptions (real arg-spec `options:`), so
    # a non-dict value dies in _list_no_log_values' string-to-dict pass
    # with the BARE check_type_dict wording (live-verified), not the
    # wrapped "argument ... is of type" one.
    SUBOPTION_DICT_PARAMS = %w[build push_args]

    # Real's suboption lists, in argument_spec order (only the sort order
    # matters for the "Supported parameters include:" list).
    BUILD_SUBOPTIONS     = %w[annotation force_rm file container_file format cache rm volume extra_args target]
    PUSH_ARGS_SUBOPTIONS = %w[compress format remove_signatures sign_by dest transport extra_args]
    SUB_SPEC_KEYS        = {"build" => BUILD_SUBOPTIONS, "push_args" => PUSH_ARGS_SUBOPTIONS}
    # The same suboption lists in argument_spec shape, for the rejected
    # key's own "Supported parameters include:" rendering: push_args' dest
    # spells `destination` as a legal alias there too.
    SUB_SPEC_RENDER = {
      "build"     => BUILD_SUBOPTIONS.to_h { |key| {key, [] of String} },
      "push_args" => PUSH_ARGS_SUBOPTIONS.to_h { |key| {key, key == "dest" ? ["destination"] : [] of String} },
    }

    # AnsibleModule also defaults a dict option's suboptions when the
    # option itself was never given, so a bare `state: build` still builds
    # with 1.17.0's declared --format oci / --rm pair while --force-rm and
    # --no-cache stay off.
    BUILD_DEFAULTS = {
      "force_rm" => JSON::Any.new(false),
      "format"   => JSON::Any.new("oci"),
      "cache"    => JSON::Any.new(true),
      "rm"       => JSON::Any.new(true),
    }

    # The result dict main() exits with: changed, actions,
    # podman_actions, image, stdout - then the diff a quadlet write adds,
    # then the engine's stdout_lines and failed.
    KEY_ORDER = %w[changed actions podman_actions image stdout diff stdout_lines failed]

    # A module body's fail_json, raised so the deep helpers (find_image,
    # pull_image, build_image, push_result) can end the task the way
    # podman_image.py's do without threading a result through every
    # signature. #execute censors it like any other result (password is
    # no_log).
    class ModuleFailure < Exception
      getter result : PluginResult

      def initialize(@result : PluginResult)
        super(@result.msg)
      end
    end

    # The module's own state: every podman call the body makes, in order,
    # plus the result slots real keeps in its `results` dict.
    @actions = [] of String
    @podman_actions = [] of String
    @stdout = ""
    @changed = false
    @image : JSON::Any? = nil
    @image_assigned = false
    @diff : JSON::Any? = nil
    @name = ""
    @reference = ""
    @state = "present"
    @executable = ""
    @path : String? = nil
    @arch : String? = nil
    @force = false
    @pull = true
    @check_mode = false
    @build_options : Hash(String, JSON::Any)? = nil
    @context_containerfile_scanned = false
    @context_containerfile : String? = nil

    def execute : PluginResult
      # AnsibleModule's _handle_aliases runs before every other check: an
      # alias present in the task overwrites its canonical key and stays in
      # params under its own spelling (which is what the quadlet writer's
      # "authfile" param_map entry keys off - a plain `auth_file:` task
      # writes no AuthFile line, live-verified).
      resolve_param_aliases!(SPEC)

      if err = validate_arguments
        return err
      end

      # parse_repository_tag: the name's own tag/digest wins, the tag param
      # falls back to the argument spec's `latest`; `name` is the repository
      # absent()'s "Removed image ..." action prints, `reference` the full
      # image name every podman call and message carries.
      reference_parts = PluginHelpers::PodmanImage.split_reference(@params["name"]?.to_s, @params["tag"]?)
      @name = reference_parts[:name]
      @reference = reference_parts[:image_name]
      @state = @params["state"]?.presence || "present"
      @path = @params["path"]?.presence
      @arch = @params["arch"]?.presence
      @force = true?(@params["force"]?)
      @pull = true?(@params["pull"]?, default: true)
      @check_mode = true?(@params["_ansible_check_mode"]?)

      # `command` is a shell BUILTIN and Ansible runs every podman invocation through
      # run_command (a shell), so this probe goes through one too - the
      # engine's metacharacter-free argv fast path would otherwise try to
      # exec a binary literally named "command".
      executable_param = @params["executable"]?.presence || "podman"
      bin_ok = remote_exec("command -v #{Shell.quote_arg(executable_param)}", force_shell: true)
      return censor(PluginResult.new(changed: false, failed: true,
        msg: missing_executable_message(executable_param))) if bin_ok[:exit_code] != 0
      # Real records every invocation's full command line in podman_actions,
      # resolved path first.
      @executable = bin_ok[:stdout].strip

      # Every result goes through remove_values, on the success path too - a
      # successful `--creds user:password` pull reports the credential in
      # podman_actions as `user:********` (live-verified).
      result = begin
        case @state
        when "absent"
          absent
        when "quadlet"
          make_quadlet
        else
          present
        end
      rescue error : ModuleFailure
        error.result
      end
      censor(result)
    end

    # ------------------------------------------------------------------
    # present(): find, then build/pull when needed, then push.
    # ------------------------------------------------------------------
    private def present : PluginResult
      image = find_image
      digest_before = image ? digest_of(image) : nil
      existing_containerfile_hash = ""
      if image
        labels = entry(image).try(&.["Labels"]?).try(&.as_h?)
        if label = labels.try(&.["containerfile.hash"]?).try(&.as_s?)
          existing_containerfile_hash = label
        end
      end
      args_containerfile_hash = args_containerfile_hash()

      # A moved Containerfile is a rebuild trigger exactly when BOTH the
      # image's own `containerfile.hash` label and the task's context hash
      # exist and differ (podman_image.py present()).
      both_hashes_differ = !args_containerfile_hash.nil? &&
                           !existing_containerfile_hash.empty? &&
                           args_containerfile_hash != existing_containerfile_hash

      if image.nil? || @force || both_hashes_differ
        if @state == "build" || @path
          build_file = build_option("file").try(&.as_s?).try(&.presence)
          container_file = build_option("container_file").try(&.as_s?).try(&.presence)
          if build_file && container_file
            raise ModuleFailure.new(fail("Cannot specify both build file and container file content!"))
          end
          if @path.nil? && build_file
            @path = File.dirname(build_file)
          elsif @path.nil? && build_file.nil? && container_file.nil?
            raise ModuleFailure.new(fail("Path to build context or file is required when building an image"))
          end
          @actions << "Built image #{@reference} from #{@path || "default context"}"
          unless @check_mode
            built, build_output = build_image(args_containerfile_hash)
            @image = built
            @image_assigned = true
            @stdout = build_output
            image = built
          end
        else
          @actions << "Pulled image #{@reference}"
          unless @check_mode
            @image = pull_image
            @image_assigned = true
            image = @image
          end
        end

        if image.nil?
          image = find_image
        end

        if @check_mode
          # --check skips the pull/build entirely but still reports the
          # change (real forces changed: true instead of comparing digests).
          @changed = true
        else
          # The digest the image had BEFORE this run versus the one it has
          # now - a re-pull that lands on the same digest is not a change.
          digest_after = image ? digest_of(image) : nil
          @changed = digest_before != digest_after
        end
      end

      if push?
        pushed_image, output = push_result
        @image = pushed_image
        @image_assigned = true
        @stdout = "#{@stdout}\n#{output}"
      end

      @image = image unless @image_assigned
      success_result
    end

    # ------------------------------------------------------------------
    # absent(): report the removal, then run it.
    # ------------------------------------------------------------------
    private def absent : PluginResult
      # podman_image.py's absent() probes the image AND the plain-ID list
      # before deciding, so both calls are in podman_actions either way.
      image = find_image
      image_id = find_image_id

      if image
        # The action names the REPOSITORY (self.name), not the tagged
        # reference, and the image key becomes {"state": "Deleted"} - the
        # found inspect list is never assigned to it.
        @actions << "Removed image #{@name}"
        @changed = true
        @image = JSON.parse(%({"state":"Deleted"}))
        @image_assigned = true
        remove_image(@reference, "image") unless @check_mode
      elsif image_id
        @actions << "Removed image with id #{@reference}"
        @changed = true
        @image = JSON.parse(%({"state":"Deleted"}))
        @image_assigned = true
        remove_image(image_id, "image with id") unless @check_mode
      end

      success_result
    end

    # ------------------------------------------------------------------
    # quadlet: write/refresh the systemd generator file. No podman call.
    # ------------------------------------------------------------------
    private def make_quadlet : PluginResult
      quadlet_dir = @params["quadlet_dir"]?.presence || default_quadlet_dir
      name = @params["name"]?.presence
      filename_param = @params["quadlet_filename"]?.presence
      if name.nil? && filename_param.nil?
        raise ModuleFailure.new(fail("Filename for image is required for creating a quadlet file."))
      end

      # The issuer's file name: the name's last path element without its
      # tag (`quay.io/org/team/img:2.1` -> img.image), or quadlet_filename
      # with .image appended when it does not already end in it.
      base_name = name ? name.split("/").last.split(":").first : ""
      quad_file_name = filename_param
      if quad_file_name && !quad_file_name.ends_with?(".image")
        quad_file_name = "#{quad_file_name}.image"
      end
      quadlet_file_path = File.join(quadlet_dir, quad_file_name || "#{base_name}.image")

      check_quadlet_directory(quadlet_dir) unless @check_mode

      # A brand-new file gets 1.17.0's 0640 default; an existing one keeps
      # its mode unless quadlet_file_mode asks for another.
      mode = quadlet_mode(quadlet_file_path)
      mode = 0o640 if mode.nil? && !File.exists?(quadlet_file_path)

      content = quadlet_content
      file_diff = quadlet_file_diff(quadlet_file_path, content)
      if file_diff
        unless @check_mode
          File.write(quadlet_file_path, content)
          File.chmod(quadlet_file_path, mode) if mode
        end
        @changed = true
        @diff = JSON.parse({"before" => file_diff[0], "after" => file_diff[1]}.to_json)
      elsif mode
        # Same content: the only possible change left is the mode, and
        # real reports it as a {before, after} mode dict, not text.
        current = lstat_mode_bits(quadlet_file_path)
        if current && current != mode
          File.chmod(quadlet_file_path, mode) unless @check_mode
          @changed = true
          @diff = JSON.parse(
            {"before" => {"mode" => sprintf("0%03o", current)},
             "after"  => {"mode" => sprintf("0%03o", mode)}}.to_json)
        end
      end

      success_result
    end

    private def default_quadlet_dir : String
      # quadlet.py: euid 0 gets QUADLET_ROOT_PATH, anyone else
      # QUADLET_NON_ROOT_PATH under their passwd home.
      if LibC.geteuid == 0
        "/etc/containers/systemd/"
      else
        File.join(home_directory, ".config/containers/systemd/")
      end
    end

    # os.path.expanduser("~") - the passwd home, not $HOME (the two part on
    # a sudo'd task: the effective uid's entry wins in expanduser).
    private def home_directory : String
      System::User.find_by?(id: LibC.geteuid.to_s).try(&.home_directory) || ENV["HOME"]? || ""
    end

    # os.access(dir, W_OK) / os.access(file, R_OK) without the deprecated
    # File.writable?/readable? wrappers.
    private def writable_directory?(path : String) : Bool
      LibC.access(path, LibC::W_OK) == 0
    end

    private def readable_file?(path : String) : Bool
      LibC.access(path, LibC::R_OK) == 0
    end

    # quadlet.py's check_quadlet_directory.
    private def check_quadlet_directory(dir : String) : Nil
      unless Dir.exists?(dir)
        begin
          Dir.mkdir_p(dir)
        rescue error
          raise ModuleFailure.new(fail("Directory for quadlet_file can't be created: #{error.message}"))
        end
      end
      unless writable_directory?(dir)
        raise ModuleFailure.new(fail("Directory for quadlet_file is not writable: #{dir}"))
      end
    end

    # ImageQuadlet's param_map, in declaration order: only the entries whose
    # key is also a MODULE param can ever fire, and "authfile" (not
    # "auth_file") is the one the map names. quadlet_options' lines follow
    # the generated ones under their own leading newline.
    private def quadlet_content : String
      lines = [] of String
      if value = @params["arch"]?.presence
        lines << "Arch=#{value}"
      end
      if value = @params["authfile"]?.presence
        lines << "AuthFile=#{value}"
      end
      if value = @params["ca_cert_dir"]?.presence
        lines << "CertDir=#{value}"
      end
      if creds = creds_value
        lines << "Creds=#{creds}"
      end
      if value = @params["name"]?.presence
        lines << "Image=#{value}"
      end
      if raw = @params["validate_certs"]?
        lines << "TLSVerify=#{true?(raw) ? "true" : "false"}"
      end
      custom = [] of String
      if options = @params["quadlet_options"]?
        custom = parse_sub_list(options).map { |item| item.as_s? || "" }
      end
      custom_text = custom.empty? ? "" : "\n#{custom.join("\n")}"
      "[Image]\n#{lines.join("\n")}#{custom_text}\n"
    end

    # quadlet.py's compare_systemd_file_content: comments are ignored, the
    # comparison is order-insensitive, and a missing file is "everything is
    # new" with an empty before side (real renders both sides with a
    # trailing newline).
    private def quadlet_file_diff(path : String, content : String) : Tuple(String, String)?
      return {"\n", "#{content}\n"} unless File.exists?(path)
      current = strip_quadlet_comments(File.read(path))
      wanted = strip_quadlet_comments(content)
      return nil if current == wanted
      current_lines = PluginHelpers::AnsibleSplitlines.split(current)
      wanted_lines = PluginHelpers::AnsibleSplitlines.split(wanted)
      removed = current_lines.reject { |line| wanted_lines.includes?(line) }
      added = wanted_lines.reject { |line| current_lines.includes?(line) }
      {removed.join("\n"), added.join("\n")}
    end

    private def strip_quadlet_comments(content : String) : String
      PluginHelpers::AnsibleSplitlines.split(content).reject { |line| line.starts_with?("#") }.join("\n")
    end

    # quadlet_file_mode is a raw option: a YAML integer reaches the module
    # as an int (used as-is), a string is octal when it parses as octal and
    # a symbolic mode otherwise (real: int(mode, 8), then
    # _symbolic_mode_to_octal against the existing file's bits).
    private def quadlet_mode(path : String) : Int32?
      raw = @params["quadlet_file_mode"]?
      return nil if raw.nil?
      if native = non_string_param("quadlet_file_mode")
        return native.as_i64.to_i32 if native.raw.is_a?(Int64)
      end
      if numeric = PluginHelpers::FileAttrs.parse_mode(raw)
        return numeric
      end
      current = lstat_mode_bits(path)
      begin
        resolve_symbolic_mode(current || 0, raw)
      rescue InvalidModeError
        raise ModuleFailure.new(fail("mode must be in octal or symbolic form"))
      end
    end

    # ------------------------------------------------------------------
    # The module's podman calls, each one recorded in podman_actions.
    # ------------------------------------------------------------------

    # Ansible hands the executable and every argv element to run_command as
    # separate elements, so metacharacters in a task param are inert there;
    # the recorded podman_actions line is the plain space-joined argv.
    private def podman(argv : Array(String)) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      @podman_actions << "#{@executable} #{argv.join(" ")}"
      remote_exec("#{Shell.quote_arg(@executable)} #{argv.map { |arg| Shell.quote_arg(arg) }.join(" ")}")
    end

    # podman_image.py's inspect_image(): `podman inspect <name> --format
    # json`. _run never passes ignore_errors here, so a non-zero exit dies
    # in run_podman_command with the command list printed twice - once as
    # {command} (executable included), once as {args} (argv only), because
    # it extends the former with the latter before formatting.
    private def inspect_image(image_name : String? = nil) : JSON::Any?
      target = image_name || @reference
      result = podman(["inspect", target, "--format", "json"])
      if result[:exit_code] != 0
        raise ModuleFailure.new(fail(
          "Failed to run #{python_list([@executable, "inspect", target, "--format", "json"])} " \
          "#{python_list(["inspect", target, "--format", "json"])}: #{result[:stderr]}"))
      end
      parsed = (JSON.parse(result[:stdout].strip) rescue nil)
      if parsed.nil?
        raise ModuleFailure.new(fail("Failed to parse JSON output from podman inspect: #{result[:stdout]}"))
      end
      entries(parsed).empty? ? nil : parsed
    end

    # podman_image.py's find_image(): `image exists` gates everything, an
    # inspect runs first (discarded), the `image ls --format json` list is
    # what the result's `image` key carries, and a second inspect supplies
    # the Architecture the arch filter reads.
    private def find_image : JSON::Any?
      return nil unless podman(["image", "exists", @reference])[:exit_code] == 0
      inspect_image
      listing = podman(["image", "ls", @reference, "--format", "json"])
      images = (JSON.parse(listing[:stdout].strip) rescue nil)
      if images.nil?
        raise ModuleFailure.new(fail("Failed to parse JSON output from podman image ls: #{listing[:stdout]}"))
      end
      return nil if entries(images).empty?
      inspected = inspect_image
      return images if @arch.nil? || target_arch?(inspected)
      nil
    end

    # _is_target_arch: `arch and inspect_json[0]["Architecture"] == arch`.
    private def target_arch?(inspected : JSON::Any?) : Bool
      return false unless arch = @arch
      entry(inspected).try(&.["Architecture"]?).try(&.as_s?) == arch
    end

    # podman_image.py's find_image_id(): `re.sub(":.*$", "", image_name)` -
    # everything from the first ":" on - matched as a PREFIX of any
    # `image ls --quiet --no-trunc` candidate (sha256: stripped), so
    # `state: absent` by image ID finds it. A registry port stays whole
    # only in the reference, never here: `localhost:5000/img:1` wanted is
    # `localhost`.
    private def find_image_id : String?
      wanted = @reference.sub(/:.*$/, "")
      listing = podman(["image", "ls", "--quiet", "--no-trunc"])
      PluginHelpers::AnsibleSplitlines.split(listing[:stdout]).each do |candidate|
        id = candidate.sub(/\Asha256:/, "")
        return wanted if id.starts_with?(wanted)
      end
      nil
    end

    # podman_image.py's pull_image(). Every flag is appended in the module's
    # own order, and the reference is followed by `-q` (real asks podman for
    # the ID alone, then inspects THAT, which is why its inspect-by-ID digest
    # can differ from an inspect-by-tag one).
    private def pull_image : JSON::Any?
      argv = ["pull", @reference, "-q"]
      if arch = @arch
        argv += ["--arch", arch]
      end
      if auth_file = @params["auth_file"]?.presence
        argv += ["--authfile", auth_file]
      end
      if creds = creds_value
        argv += ["--creds", creds]
      end
      if validate_certs = @params["validate_certs"]?
        argv << (true?(validate_certs) ? "--tls-verify" : "--tls-verify=false")
      end
      if ca_cert_dir = @params["ca_cert_dir"]?.presence
        argv += ["--cert-dir", ca_cert_dir]
      end
      if extra = @params["pull_extra_args"]?.presence
        argv += Shell.shlex_split(extra)
      end

      result = podman(argv)
      if result[:exit_code] != 0
        # pull: false turns the failure into "the image is not here and I was
        # told not to fetch it", with Python's own bool rendering.
        message = if @pull
                    "Failed to pull image #{@reference}"
                  else
                    "Failed to find image #{@reference} locally, image pull set to #{@pull ? "True" : "False"}"
                  end
        raise ModuleFailure.new(fail(message))
      end
      inspect_image(result[:stdout].strip)
    end

    # podman_image.py's remove_image()/remove_image_id(): `rmi <target>`
    # plus --force only when the task asked for it, so an image still
    # used by a container fails here exactly as it does in real.
    private def remove_image(target : String, label : String) : String
      argv = ["rmi", target]
      argv << "--force" if @force
      result = podman(argv)
      if result[:exit_code] != 0
        raise ModuleFailure.new(fail("Failed to remove #{label} #{target}. #{result[:stderr]}"))
      end
      result[:stdout]
    end

    # podman_image.py's build_image(): the flag order is the module's, the
    # Containerfile hash lands as a --label so a later run can tell the
    # context moved, and the build context is the LAST argv element.
    private def build_image(containerfile_hash : String?) : Tuple(JSON::Any?, String)
      argv = ["build", "-t", @reference]
      if validate_certs = @params["validate_certs"]?
        argv << (true?(validate_certs) ? "--tls-verify" : "--tls-verify=false")
      end
      if annotations = build_option("annotation").try(&.as_h?)
        annotations.each { |key, value| argv += ["--annotation", "#{key}=#{json_scalar(value)}"] }
      end
      if ca_cert_dir = @params["ca_cert_dir"]?.presence
        argv += ["--cert-dir", ca_cert_dir]
      end
      argv << "--force-rm" if sub_bool(build_option("force_rm"))
      if format = build_option("format").try(&.as_s?).try(&.presence)
        argv += ["--format", format]
      end
      if arch = @arch
        argv += ["--arch", arch]
      end
      argv << "--no-cache" unless sub_bool(build_option("cache"))
      argv << "--rm" if sub_bool(build_option("rm"))
      if file = build_option("file").try(&.as_s?).try(&.presence)
        argv += ["--file", file]
      end

      # build.container_file is written to a Containerfile under the build
      # context (or /tmp) whose name carries Python's float time; the file
      # is left behind when the build fails, exactly like real.
      container_file_txt = build_option("container_file").try(&.as_s?).try(&.presence)
      generated_containerfile : String? = nil
      if container_file_txt
        generated = File.join(@path || Dir.tempdir,
          "Containerfile.generated_by_ansible_#{python_time}")
        File.write(generated, container_file_txt)
        generated_containerfile = generated
        argv += ["--file", generated]
      end

      argv += ["--label", "containerfile.hash=#{containerfile_hash}"] if containerfile_hash
      if volume = build_option("volume").try(&.as_a?)
        volume.each do |item|
          if value = item.as_s?
            argv += ["--volume", value] unless value.empty?
          end
        end
      end
      if auth_file = @params["auth_file"]?.presence
        argv += ["--authfile", auth_file]
      end
      if creds = creds_value
        argv += ["--creds", creds]
      end
      if extra = build_option("extra_args").try(&.as_s?).try(&.presence)
        argv += Shell.shlex_split(extra)
      end
      if target = build_option("target").try(&.as_s?).try(&.presence)
        argv += ["--target", target]
      end
      if path = @path
        argv << path
      end

      result = podman(argv)
      if result[:exit_code] != 0
        raise ModuleFailure.new(fail(
          "Failed to build image #{@reference}: #{result[:stdout]} #{result[:stderr]}"))
      end
      if generated = generated_containerfile
        File.delete?(generated)
      end
      {inspect_image(id_from_output(result[:stdout])), result[:stdout] + result[:stderr]}
    end

    # _get_id_from_output(startswith="-->"): the text after the last space
    # of each "--> ..." line, the last one winning; with no such line every
    # output line is a candidate.
    private def id_from_output(output : String) : String?
      ids = [] of String
      PluginHelpers::AnsibleSplitlines.split(output).each do |line|
        next unless line.starts_with?("-->")
        parts = line.split(" ")
        ids << parts.last if parts.size > 1
      end
      ids = PluginHelpers::AnsibleSplitlines.split(output) if ids.empty?
      ids.last?
    end

    # podman_image.py's push_image(): the action line IS the argv, the
    # destination goes through the module's own transport/dest formatting,
    # and a failed push fails with podman's stdout/stderr attached.
    private def push_result : Tuple(JSON::Any?, String)
      push_args = suboption_options("push_args")
      argv = ["push"]
      if validate_certs = @params["validate_certs"]?
        argv << (true?(validate_certs) ? "--tls-verify" : "--tls-verify=false")
      end
      if ca_cert_dir = @params["ca_cert_dir"]?.presence
        argv += ["--cert-dir", ca_cert_dir]
      end
      if creds = creds_value
        argv += ["--creds", creds]
      end
      if auth_file = @params["auth_file"]?.presence
        argv += ["--authfile", auth_file]
      end
      argv << "--compress" if sub_bool(push_args["compress"]?)
      if format = push_args["format"]?.try(&.as_s?).try(&.presence)
        argv += ["--format", format]
      end
      argv << "--remove-signatures" if sub_bool(push_args["remove_signatures"]?)
      if sign_by = push_args["sign_by"]?.try(&.as_s?).try(&.presence)
        argv += ["--sign-by", sign_by]
      end
      if extra = push_args["extra_args"]?.try(&.as_s?).try(&.presence)
        argv += Shell.shlex_split(extra)
      end
      argv << @reference

      # An explicitly empty dest is NOT "unset" here: the module's own guard
      # turns it into "Destination must be a full URL ...".
      destination = push_args["dest"]? || push_args["destination"]?
      destination_value = destination.nil? ? nil : json_scalar(destination)
      transport = push_args["transport"]?.try(&.as_s?).try(&.presence)
      dest_string = PluginHelpers::PodmanImage.push_destination(@name, @reference, destination_value, transport)
      if !dest_string.includes?("/") && !dest_string.includes?("@") && !dest_string.includes?("docker-daemon")
        raise ModuleFailure.new(fail(
          "Destination must be a full URL or path to a directory with image name and tag."))
      end
      argv << dest_string

      @actions << argv.join(" ")
      @changed = true
      stdout_text = ""
      stderr_text = ""
      # The push itself is check-mode gated, but the inspect that closes
      # push_image() is not - --check still records it.
      unless @check_mode
        result = podman(argv)
        stdout_text = result[:stdout]
        stderr_text = result[:stderr]
        if result[:exit_code] != 0
          failure = PluginResult.new(changed: false, failed: true, msg: "Failed to push image #{@reference}")
          failure.extra["actions"] = json_strings(@actions)
          failure.extra["podman_actions"] = json_strings(@podman_actions)
          failure.extra["stdout"] = JSON::Any.new(stdout_text)
          failure.extra["stderr"] = JSON::Any.new(stderr_text)
          failure.extra["stdout_lines"] = json_strings(PluginHelpers::AnsibleSplitlines.split(stdout_text))
          failure.extra["stderr_lines"] = json_strings(PluginHelpers::AnsibleSplitlines.split(stderr_text))
          raise ModuleFailure.new(failure)
        end
      end
      {inspect_image, stdout_text + stderr_text}
    end

    # ------------------------------------------------------------------
    # Result assembly
    # ------------------------------------------------------------------
    private def success_result : PluginResult
      result = PluginResult.new(changed: @changed, failed: false, failed_flag: false)
      result.key_order = KEY_ORDER
      result.extra["actions"] = json_strings(@actions)
      result.extra["podman_actions"] = json_strings(@podman_actions)
      result.extra["image"] = @image || JSON.parse("{}")
      result.extra["stdout"] = JSON::Any.new(@stdout)
      result.extra["stdout_lines"] = json_strings(PluginHelpers::AnsibleSplitlines.split(@stdout))
      result.diff = @diff if @diff
      result
    end

    private def fail(message : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: message)
    end

    private def json_strings(values : Array(String)) : JSON::Any
      JSON::Any.new(values.map { |value| JSON::Any.new(value) })
    end

    # Python's list repr, which run_podman_command's failure message embeds.
    private def python_list(values : Array(String)) : String
      "[#{values.map { |value| "'#{value}'" }.join(", ")}]"
    end

    # Python len() of a parsed JSON body: a list counts its elements, a
    # dict counts 1, anything else counts 0 (inspect_image's empty check).
    private def entries(value : JSON::Any) : Array(JSON::Any)
      case value.raw
      when Array then value.as_a
      when Hash  then [value]
      else            [] of JSON::Any
      end
    end

    private def entry(value : JSON::Any?) : JSON::Any?
      return nil unless value
      entries(value).first?
    end

    # image[0].get("Digest", image[0].get("digest")) - the idempotency key.
    private def digest_of(image : JSON::Any) : String?
      first = entry(image)
      digest = first.try(&.["Digest"]?) || first.try(&.["digest"]?)
      digest.try(&.as_s?)
    end

    # `user:password` exactly when BOTH are given, like the module's own
    # `if self.username and self.password` (required_together guarantees
    # both or neither).
    private def creds_value : String?
      username = @params["username"]?.presence
      password = @params["password"]?.presence
      return nil unless username && password
      "#{username}:#{password}"
    end

    private def push? : Bool
      true?(@params["push"]?)
    end

    # ------------------------------------------------------------------
    # build/push_args sub-dicts (real hands the module dicts; krikri's wire
    # carries them as JSON text, and AnsibleModule has already filled the
    # declared defaults).
    # ------------------------------------------------------------------
    private def build_options : Hash(String, JSON::Any)
      @build_options ||= begin
        options = suboption_options("build")
        BUILD_DEFAULTS.each { |key, value| options[key] = value unless options.has_key?(key) }
        options
      end
    end

    private def build_option(key : String) : JSON::Any?
      build_options[key]?
    end

    private def suboption_options(param : String) : Hash(String, JSON::Any)
      raw = @params[param]?
      return {} of String => JSON::Any unless raw
      parsed = (JSON.parse(raw) rescue nil)
      parsed.try(&.as_h?) || {} of String => JSON::Any
    end

    # A suboption value as podman would see it: bools render True/False in
    # Python's str(), which is what the annotation/volume joins need.
    private def json_scalar(value : JSON::Any) : String
      case raw = value.raw
      when Bool then raw ? "True" : "False"
      when Nil  then "None"
      else           value.as_s? || value.to_json
      end
    end

    private def sub_bool(value : JSON::Any?) : Bool
      case raw = value.try(&.raw)
      when Bool           then raw
      when String         then true?(raw)
      when Int64, Float64 then raw != 0
      else                     false
      end
    end

    # build's Containerfile hash: sha256 of the Containerfile the build
    # will use (build.file, build.container_file, or the one in the
    # context) - see #containerfile_contents for the single scan/read.
    private def args_containerfile_hash : String?
      return nil unless should_hash_containerfile?
      contents = containerfile_contents
      return nil if contents.nil? || contents.empty?
      Digest::SHA256.hexdigest(contents.to_slice)
    end

    private def should_hash_containerfile? : Bool
      !context_containerfile.nil? ||
        !build_option("file").nil? ||
        !build_option("container_file").nil?
    end

    # _get_containerfile_contents: container_file text wins, else the
    # build.file path, else the context's Containerfile/Dockerfile -
    # read only when os.access(R_OK) passes, so an unreadable file
    # simply contributes no hash instead of failing the task.
    private def containerfile_contents : String?
      contents = build_option("container_file").try(&.as_s?).try(&.presence)
      return contents if contents
      filename = build_option("file").try(&.as_s?).try(&.presence) || context_containerfile
      return nil unless filename
      File.read(filename) if readable_file?(filename)
    end

    # _find_containerfile_from_context, memoized: present() and the
    # contents read each need it, and the context does not move mid-run
    # (@path is only assigned before either runs, in build dispatch).
    private def context_containerfile : String?
      return @context_containerfile if @context_containerfile_scanned
      @context_containerfile_scanned = true
      path = @path
      return nil unless path
      %w[Containerfile Dockerfile].each do |fname|
        candidate = File.join(path, fname)
        return @context_containerfile = candidate if File.exists?(candidate)
      end
      nil
    end

    # Python's `"%s" % time.time()` - the generated Containerfile's name.
    private def python_time : String
      sprintf("%.6f", Time.utc.to_unix_f)
    end

    # ------------------------------------------------------------------
    # AnsibleModule validation, in arg_spec.ArgumentSpecValidator validate
    # order: _list_no_log_values' dict-shape pass (inside #validate_types) ->
    # mutually_exclusive -> required -> types (declaration order) ->
    # choices -> required_together -> build/push_args sub-spec types then
    # choices (inside #validate_types/#validate_choices) -> unsupported
    # (deferred to last). All of it precedes the podman executable probe
    # in real, so it is the byte-comparable surface when no podman binary
    # exists on the target.
    # ------------------------------------------------------------------
    private def validate_arguments : PluginResult?
      if err = validate_mutually_exclusive
        return err
      end

      if err = validate_required
        return err
      end

      if err = validate_types
        return err
      end

      if err = validate_choices
        return err
      end

      if err = validate_required_together
        return err
      end

      if err = validate_suboptions
        return err
      end

      validate_unsupported
    end

    private def validate_mutually_exclusive : PluginResult?
      groups = [%w[auth_file username], %w[auth_file password]]
      violating = groups.select do |group|
        group.count { |param| present_with_alias?(param) } > 1
      end
      return nil if violating.empty?
      PluginResult.new(changed: false, failed: true,
        msg: "parameters are mutually exclusive: #{violating.map(&.join("|")).join(", ")}")
    end

    private def present_with_alias?(param : String) : Bool
      return true if @params[param]?
      (SPEC[param]? || %w[]).any? { |alias_name| @params[alias_name]? }
    end

    private def validate_required : PluginResult?
      return nil if @params["name"]?
      missing_required_error(["name"])
    end

    private def validate_types : PluginResult?
      # Merged-spec declaration order: pull/push/force/validate_certs bools.
      # build/push_args suboptions are validated later, by
      # #validate_suboptions (real's _validate_sub_spec pass).
      {"pull", "push", "force", "validate_certs"}.each do |param|
        next unless raw = @params[param]?
        next if bool_convertible?(raw)
        return bool_type_error(param, raw)
      end
      SUBOPTION_DICT_PARAMS.each do |param|
        next unless raw = @params[param]?
        if err = check_suboption_dict_type(param, raw)
          return err
        end
      end
      nil
    end

    # A dict param WITH suboptions fails in _list_no_log_values' element
    # conversion pass (before the type stage): every non-hash value dies
    # with the BARE check_type_dict wording - a plain string directly,
    # a list element-by-element.
    private def check_suboption_dict_type(param : String, raw : String) : PluginResult?
      case value = (JSON.parse(raw) rescue nil).try(&.raw)
      when Hash
        nil
      when Array
        value.each do |element|
          case raw_element = element.raw
          when String
            if err = check_dict_type_string(raw_element)
              return err
            end
          when Int64, Float64, Bool
            return PluginResult.new(changed: false, failed: true,
              msg: "Value '#{raw_element}' in the sub parameter field '#{param}' must by a dict, not '#{python_type_name(raw_element)}'")
          end
        end
        nil
      when String, Nil
        check_dict_type_string(value || raw)
      end
    end

    private def python_type_name(value) : String
      case value
      when Int64   then "int"
      when Float64 then "float"
      when Bool    then "bool"
      else              "str"
      end
    end

    # Bare check_type_dict: strings try JSON (when they look like
    # objects) then k1=v1,k2=v2 pairs; everything else fails.
    private def check_dict_type_string(value : String) : PluginResult?
      stripped = value.strip
      if stripped.starts_with?("{")
        begin
          return nil if JSON.parse(stripped).as_h?
        rescue
        end
        return PluginResult.new(changed: false, failed: true,
          msg: "unable to evaluate string as dictionary")
      end
      return nil if value.includes?("=")
      PluginResult.new(changed: false, failed: true,
        msg: "dictionary requested, could not parse JSON or key=value")
    end

    private def validate_choices : PluginResult?
      state = @params["state"]? || "present"
      return choices_error("state", %w[absent present build quadlet], state) unless %w[absent present build quadlet].includes?(state)
      nil
    end

    # 1.17.0's build/build_args and push_args suboptions, in argument_spec
    # declaration order - the iteration order _validate_sub_spec checks
    # types in (then choices). push_args' dest alias `destination` is
    # resolved before the check, exactly like _handle_aliases there.
    BUILD_SUBSPEC = {
      "annotation"     => "dict",
      "force_rm"       => "bool",
      "file"           => "str",
      "container_file" => "str",
      "format"         => "str",
      "cache"          => "bool",
      "rm"             => "bool",
      "volume"         => "list",
      "extra_args"     => "str",
      "target"         => "str",
    }
    PUSH_SUBSPEC = {
      "compress"          => "bool",
      "format"            => "str",
      "remove_signatures" => "bool",
      "sign_by"           => "str",
      "dest"              => "str",
      "extra_args"        => "str",
      "transport"         => "str",
    }
    SUB_SPECS   = {"build" => BUILD_SUBSPEC, "push_args" => PUSH_SUBSPEC}
    SUB_CHOICES = {
      "build.format"        => %w[oci docker],
      "push_args.format"    => %w[oci v2s1 v2s2],
      "push_args.transport" => %w[dir docker-archive docker-daemon oci-archive ostree docker],
    }

    # _validate_sub_spec, after the top-level passes: for build then
    # push_args (spec order), every suboption's TYPE in declaration order
    # (bool / dict / str / list, with the "found in '<parent>'." splice),
    # then every suboption's CHOICES. Unsupported suboption keys stay
    # deferred to #validate_unsupported, as real defers them.
    private def validate_suboptions : PluginResult?
      SUBOPTION_DICT_PARAMS.each do |param|
        options = suboption_options(param)
        options["dest"] = options["destination"] if param == "push_args" && options["destination"]?
        spec = SUB_SPECS[param]
        spec.each do |key, type|
          value = options[key]?
          next unless value
          if err = suboption_type_error(param, key, type, value)
            return err
          end
        end
        spec.each_key do |key|
          allowed = SUB_CHOICES["#{param}.#{key}"]?
          next unless allowed
          value = options[key]?
          next unless value
          text = suboption_python_str(value)
          next if allowed.includes?(text)
          return PluginResult.new(changed: false, failed: true,
            msg: "value of #{key} must be one of: #{allowed.join(", ")}, got: #{text} found in #{param}")
        end
      end
      nil
    end

    # _validate_argument_types for one suboption. Bool: native strings
    # through boolean(), native bools/numbers pass. Dict (annotation):
    # check_type_dict, wrapped with the found-in splice. Str/list accept
    # every scalar check_type_str/check_type_list converts (the choices
    # pass above still sees the Python str() spelling).
    private def suboption_type_error(param : String, key : String, type : String, value : JSON::Any) : PluginResult?
      case type
      when "bool"
        raw = value.raw
        return nil if raw.is_a?(Bool) || raw.is_a?(Int64) || raw.is_a?(Float64)
        text = value.as_s? || ""
        return nil if bool_convertible?(text)
        PluginResult.new(changed: false, failed: true,
          msg: PluginHelpers::BoolConversion.sub_error(param, key, text))
      when "dict"
        return nil if value.as_h?
        detail = case raw = value.raw
                 when Array  then "<class 'list'> cannot be converted to a dict"
                 when String then check_dict_type_string(raw).try(&.msg) || "dictionary requested, could not parse JSON or key=value"
                 else             "#{python_class_repr(raw)} cannot be converted to a dict"
                 end
        PluginResult.new(changed: false, failed: true,
          msg: "argument '#{key}' is of type #{python_native_type(value)} found in '#{param}'. " \
               "and we were unable to convert to dict: #{detail}")
      end
    end

    private def python_native_type(value : JSON::Any) : String
      case value.raw
      when String  then "str"
      when Array   then "list"
      when Hash    then "dict"
      when Bool    then "bool"
      when Int64   then "int"
      when Float64 then "float"
      else              "NoneType"
      end
    end

    private def python_class_repr(raw) : String
      name = case raw
             when String  then "str"
             when Array   then "list"
             when Hash    then "dict"
             when Bool    then "bool"
             when Int64   then "int"
             when Float64 then "float"
             else              "NoneType"
             end
      "<class '#{name}'>"
    end

    # Python str() of a JSON scalar as a choices check prints it
    # (`got: True` for true, `got: 5` for 5).
    private def suboption_python_str(value : JSON::Any) : String
      case raw = value.raw
      when Bool then raw ? "True" : "False"
      when Nil  then "None"
      else           value.as_s? || raw.to_s
      end
    end

    private def validate_required_together : PluginResult?
      has_username = present_with_alias?("username")
      has_password = present_with_alias?("password")
      if (has_username || has_password) && !(has_username && has_password)
        return required_together_error(%w[username password])
      end
      nil
    end

    private def validate_unsupported : PluginResult?
      unsupported = unsupported_param_keys(@params, SPEC, SUB_SPEC_KEYS)
      return nil if unsupported.empty?
      # Real's message names the parameters it does know: for a suboption
      # key that is the parent's own suboption list (`build.bogus` ->
      # build's options), which is what a lone suboption mistake reports.
      if parent = suboption_error_scope(unsupported)
        return unsupported_params_error("containers.podman.podman_image", unsupported, SUB_SPEC_RENDER[parent])
      end
      unsupported_params_error("containers.podman.podman_image", unsupported, SPEC)
    end

    # The parent option every reported key belongs to, when they all name
    # suboptions of the SAME parent.
    private def suboption_error_scope(unsupported : Array(String)) : String?
      parents = unsupported.compact_map do |key|
        next nil unless key.includes?(".")
        key.split(".").first
      end
      return nil if parents.empty? || parents.size != unsupported.size
      parents.uniq.size == 1 ? parents.first : nil
    end

    # Real remove_values(): password is no_log, so its value never appears
    # in any part of the result - an exact whole-string match becomes
    # VALUE_SPECIFIED_IN_NO_LOG_PARAMETER and every occurrence becomes 8
    # stars, including inside podman_actions (a `--creds user:password`
    # argv is reported as `--creds user:********`).
    private def censor(result : PluginResult) : PluginResult
      secret = @params["password"]?.presence
      return result unless secret
      stars = "*" * 8
      result.msg = "VALUE_SPECIFIED_IN_NO_LOG_PARAMETER" if result.msg == secret
      result.msg = result.msg.gsub(secret, stars)
      result.extra.each do |key, value|
        result.extra[key] = censor_value(value, secret, stars)
      end
      if diff = result.diff
        result.diff = censor_value(diff, secret, stars)
      end
      result
    end

    private def censor_value(value : JSON::Any, secret : String, stars : String) : JSON::Any
      case raw = value.raw
      when String
        JSON::Any.new(raw == secret ? "VALUE_SPECIFIED_IN_NO_LOG_PARAMETER" : raw.gsub(secret, stars))
      when Array
        JSON::Any.new(raw.map { |item| censor_value(item, secret, stars) })
      when Hash
        JSON::Any.new(raw.transform_values { |item| censor_value(item, secret, stars) })
      else
        value
      end
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::PodmanImagePlugin.new(config)
plugin.run
