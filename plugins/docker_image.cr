#!/usr/bin/env crystal

require "json"
require "krikri-docker"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/docker_ref"
require "../src/krikri/plugin_helpers/docker_client"
require "../src/krikri/plugin_helpers/docker_build_api"

module Krikri
  # Docker image plugin - pulls or removes a local Docker image.
  # Compatible with Ansible's community.docker.docker_image module.
  #
  # Talks to the Docker Engine API directly - a local UNIX socket by
  # default, or a remote daemon over TCP(+TLS) via docker_host:/TLS
  # params below (see PluginHelpers::DockerClient) - the same thing
  # Ansible's own community.docker collection does, via the Docker SDK
  # for Python, using the krikri-docker shard (a fork of docr whose commit
  # history carries the reconnect/DOCKER_HOST/nullable-field/TCP+TLS fixes
  # this plugin depends on).
  #
  # Supported parameters:
  # - name: image reference, with or without a tag (required)
  # - tag: tag to use instead of a tag embedded in name: (default "latest"
  #   when name: has none)
  # - state: present (default) / absent (remove if present)
  # - source: required when state: present, same as Ansible
  #   (required_if, verified - it has no default there either). "pull",
  #   "local" and "build" are implemented; "load" (Ansible's fourth
  #   source: value) is not - it needs an image archive tar the daemon
  #   then loads, which is a separate feature. "build" tars the
  #   `build.path:` context the way the module does (see
  #   PluginHelpers::DockerBuildApi) and POSTs it to /build, and in
  #   check mode records the build it would run without contacting the
  #   daemon beyond the image lookup real does first.
  # - build: dict of build options, only used by source: build - path
  #   (required), dockerfile, pull, nocache, rm, args, etc_hosts,
  #   cache_from, target, network, platform, shm_size, labels,
  #   container_limits.
  # - check_mode
  #
  # - docker_host: / tls: / validate_certs: (alias tls_verify:) / cacert_path: /
  #   cert_path: / key_path: - connect to a remote Docker daemon over
  #   TCP(+TLS) instead of the local UNIX socket - see
  #   PluginHelpers::DockerClient's own doc comment for exact behavior
  #   (including tls_hostname:/DOCKER_TLS*/DOCKER_CERT_PATH support).
  #
  # - force_source: with state: present, re-pulls even when the image
  #   already exists locally - verified against Ansible's own
  #   `present()` source (`if not image or self.force_source:`). A
  #   forced re-pull that resolves to the exact same image digest it
  #   already had reports `changed: false` (Ansible's observed behavior
  #   re-checks the image ID before/after and resets `changed` back to
  #   false on a match - NOT an unconditional `changed: true` the way a
  #   naive reading of the trigger condition alone would suggest) -
  #   caught live against a real Docker daemon: initially implemented as
  #   unconditional `changed: true`, then found to diverge from
  #   ansible-playbook's own observed `changed: false` for this exact
  #   scenario before this was fixed.
  #
  # Not implemented: force_tag (only meaningful for Ansible's own
  # `repo_tags:`-based re-tag-to-a-different-repository feature, which
  # isn't implemented here at all - a param modifying an unimplemented
  # feature, not a standalone gap), `api_version:` (see
  # PluginHelpers::DockerClient), the load/archive/repository sources.
  class DockerImagePlugin < BasePlugin
    # Real seeds its result dict as `{"changed": False, "actions": [],
    # "image": {}}` (docker_image.py's main) and the module protocol
    # appends `failed` last - live-verified against ansible-core
    # 2.19.11 + community.docker 5.2.1. Ansible never passes msg on
    # success, so a successful result carries no `msg` key at all.
    KEY_ORDER = %w[changed actions image failed]

    # A successful build's result also carries the build output real
    # merges in after its seeded dict (results.update(build_image())), so
    # `stdout` lands after the already-present `image` key.
    BUILD_KEY_ORDER = %w[changed actions image stdout failed]

    # Ansible's own wrapper for a DockerException escaping the module body.
    API_ERROR_PREFIX = "An unexpected Docker error occurred: "

    def execute : PluginResult
      name = @params["name"]?
      unless name
        return PluginResult.new(changed: false, failed: true,
          msg: "missing required arguments: name")
      end

      state = @params["state"]? || "present"
      # Ansible's argument_spec gives state/source their choices lists, so
      # AnsibleModule's choice checks (parameters.py's exact wording)
      # fire before the required_if source check and before anything
      # daemon-contacting - previously a bogus state silently fell into
      # the absent branch and a bogus source got the scope-cut paraphrase.
      source = @params["source"]?
      if error = validate_state_and_source(state, source)
        return error
      end
      check_mode = true?(@params["_ansible_check_mode"]?)

      ref_name, default_tag = PluginHelpers::DockerRef.split(name)
      ref_tag = @params["tag"]? || default_tag
      full_ref = PluginHelpers::DockerRef.join(ref_name, ref_tag)

      client, _ = PluginHelpers::DockerClient.build(@params)
      PluginHelpers::DockerClient.connect(client, @params)
      dispatch(client, state, source, check_mode, ref_name, ref_tag, full_ref)
    rescue ex : PluginHelpers::DockerSdkError::ImagePullError
      PluginResult.new(changed: false, failed: true, msg: ex.message || "")
    rescue ex : PluginHelpers::DockerBuildApi::StreamError
      # build_image() fails the task through module.fail(), so the wording
      # it built is the result's msg.
      PluginResult.new(changed: false, failed: true, msg: ex.message || "")
    rescue ex : PluginHelpers::DockerBuildApi::ConfigurationError
      # Its DockerException raises take module main()'s wrapper.
      PluginResult.new(changed: false, failed: true, msg: "#{API_ERROR_PREFIX}#{ex.message}")
    rescue ex : KrikriDocker::Errors::DockerAPIError
      PluginResult.new(changed: false, failed: true, msg: "#{API_ERROR_PREFIX}#{PluginHelpers::DockerSdkError.api_error_text(client, @params, ex)}")
    rescue ex : PluginHelpers::DockerClient::InvalidDockerHostError | Socket::ConnectError | Socket::Addrinfo::Error
      PluginResult.new(changed: false, failed: true, msg: PluginHelpers::DockerClient.connect_failure_text(ex, @params))
    end

    private def dispatch(
      client : KrikriDocker::Client, state : String, source : String?, check_mode : Bool,
      ref_name : String, ref_tag : String, full_ref : String,
    ) : PluginResult
      api = KrikriDocker::API.new(client)
      pre_pull_id = image_id(client, full_ref)
      exists = !pre_pull_id.nil?
      force_source = true?(@params["force_source"]?)
      build = build_settings
      # main()'s own source: build pre-check runs after the client exists
      # and before ImageManager reads any build option.
      if error = validate_build_path(source, build)
        return error
      end
      # Real's ImageManager.__init__ converts the build byte sizes after
      # the client exists but before present() looks the image up, so a
      # bad value fails a pull/absent task too.
      if error = convert_build_bytes(build)
        return error
      end

      if state == "present"
        present_result(client, api, ref_name, ref_tag, full_ref, pre_pull_id, exists, force_source, check_mode, source, build)
      else
        absent_result(client, api, full_ref, exists, check_mode)
      end
    end

    private def validate_state_and_source(state : String, source : String?) : PluginResult?
      unless ["absent", "present"].includes?(state)
        return PluginResult.new(changed: false, failed: true,
          msg: "value of state must be one of: absent, present, got: #{state}")
      end

      if source && !["build", "load", "pull", "local"].includes?(source)
        return PluginResult.new(changed: false, failed: true,
          msg: "value of source must be one of: build, load, pull, local, got: #{source}")
      end

      if state == "present"
        unless source
          return PluginResult.new(changed: false, failed: true,
            msg: "state is present but all of the following are missing: source")
        end
        unless source.in?("pull", "local", "build")
          # load needs an image archive tar the daemon has to read; that
          # stays a documented scope cut (see the class doc comment).
          # `local` IS implemented - it is pure local lookup.
          return PluginResult.new(changed: false, failed: true,
            msg: "docker_image: only source: pull, source: local and source: build are implemented, got '#{source}'")
        end
      end
      nil
    end

    private def present_result(
      client : KrikriDocker::Client, api : KrikriDocker::API, ref_name : String, ref_tag : String,
      full_ref : String, pre_pull_id : String?, exists : Bool,
      force_source : Bool, check_mode : Bool, source : String?, build : JSON::Any,
    ) : PluginResult
      # source: local never touches the network - real simply looks the
      # image up and FAILS if it is not there.
      if source == "local"
        unless exists
          return PluginResult.new(changed: false, failed: true,
            msg: "Cannot find the image #{full_ref} locally.")
        end
        return image_result(client, full_ref, changed: false, actions: [] of String)
      end

      if source == "build"
        return build_result(client, ref_name, ref_tag, full_ref, pre_pull_id, exists, force_source, check_mode, build)
      end

      if exists && !force_source
        image_result(client, full_ref, changed: false, actions: [] of String)
      elsif check_mode
        # Real records the pull it WOULD do, and leaves `image` at its
        # seeded empty dict - the pull never ran, so nothing to report.
        result = PluginResult.new(changed: true, failed: false, failed_flag: false,
          actions: json_string_array(["Pulled image #{full_ref}"]),
          image: JSON.parse("{}"))
        result.key_order = KEY_ORDER
        result
      else
        # Ansible's client POSTs the pull itself and wraps any failure in
        # its own "Error pulling image <name>:<tag>" prefix around the
        # SDK's APIError text (AnsibleDockerClientBase.pull_image) - the
        # shared pull helper reproduces both halves.
        PluginHelpers::DockerSdkError.pull_image!(client, @params, ref_name, ref_tag, full_ref)
        # force_source: re-pulling an image that resolves to the
        # exact same digest it already had is a real no-op - see
        # #image_id's own doc comment for why this matters and what
        # Ansible's source does.
        unchanged = exists && image_id(client, full_ref) == pre_pull_id
        image_result(client, full_ref,
          changed: !unchanged,
          actions: ["Pulled image #{full_ref}"])
      end
    end

    # present()'s source: build arm. Real's ImageManager records the build
    # it WOULD run (action + changed) before any build I/O, so a check
    # run reports that and leaves `image` at its seeded empty dict. It
    # only gets as far as the build path check after the image lookup, so
    # an unreachable daemon fails first exactly like the module's own
    # client construction does.
    private def build_result(
      client : KrikriDocker::Client, ref_name : String, ref_tag : String, full_ref : String,
      pre_build_id : String?, exists : Bool, force_source : Bool, check_mode : Bool, settings : JSON::Any,
    ) : PluginResult
      return image_result(client, full_ref, changed: false, actions: [] of String) if exists && !force_source

      build_path = settings["path"]?.try(&.as_s?) || ""
      unless Dir.exists?(build_path)
        return PluginResult.new(changed: false, failed: true,
          msg: "Requested build path #{build_path} could not be found or you do not have access.")
      end

      actions = ["Built image #{ref_name}:#{ref_tag} from #{build_path}"]
      return build_check_mode_result(actions) if check_mode

      stdout = PluginHelpers::DockerBuildApi.build(client, settings, ref_name, ref_tag)
      # The same post-source idempotency check present() applies to every
      # source: a force_source rebuild that resolves to the image that was
      # already there is not a change.
      unchanged = exists && image_id(client, full_ref) == pre_build_id
      result = PluginResult.new(changed: !unchanged, failed: false, failed_flag: false,
        actions: json_string_array(actions),
        image: image_json_or_null(client, full_ref),
        stdout: stdout)
      result.key_order = BUILD_KEY_ORDER
      result
    end

    private def build_check_mode_result(actions : Array(String)) : PluginResult
      result = PluginResult.new(changed: true, failed: false, failed_flag: false,
        actions: json_string_array(actions),
        image: JSON.parse("{}"))
      result.key_order = KEY_ORDER
      result
    end

    # An empty build.path: is falsy to real's main() even though the
    # sub-spec's required check let it through.
    private def validate_build_path(source : String?, build : JSON::Any) : PluginResult?
      return nil unless source == "build"
      return nil unless build["path"]?.try(&.as_s?).try(&.empty?)

      PluginResult.new(changed: false, failed: true,
        msg: %(If "source" is set to "build", the "build.path" option must be specified.))
    end

    # convert_to_bytes() over the byte-sized build options
    # (ImageManager.__init__): memory/memswap accept "unlimited"/-1 the way
    # memory_swap_to_bytes does, and every failure keeps real's own
    # "Failed to convert build.<name> to bytes: <exc>" wording.
    private def convert_build_bytes(settings : JSON::Any) : PluginResult?
      if limits = settings["container_limits"]?.try(&.as_h?)
        {"memory" => nil, "memswap" => -1_i64}.each do |key, unlimited|
          value = limits[key]?
          next unless value
          begin
            limits[key] = JSON::Any.new(convert_to_bytes(value.as_s? || value.raw.to_s, unlimited))
          rescue ex
            return PluginResult.new(changed: false, failed: true,
              msg: "Failed to convert build.container_limits.#{key} to bytes: #{ex.message}")
          end
        end
      end

      if value = settings["shm_size"]?
        text = value.as_s? || value.raw.to_s
        begin
          settings.as_h["shm_size"] = JSON::Any.new(convert_to_bytes(text, nil))
        rescue ex
          return PluginResult.new(changed: false, failed: true,
            msg: "Failed to convert build.shm_size to bytes: #{ex.message}")
        end
      end

      nil
    end

    private def convert_to_bytes(value : String, unlimited : Int64?) : Int64
      return unlimited if unlimited && value.in?("unlimited", unlimited.to_s)

      PluginHelpers::DockerResources.human_to_bytes(value)
    end

    # The `build:` dict exactly as Ansible's ImageManager reads it; the
    # engine hands nested params over as their JSON text.
    private def build_settings : JSON::Any
      raw = @params["build"]?
      return JSON.parse("{}") if raw.nil? || raw.empty?

      JSON.parse(raw)
    rescue JSON::ParseException
      JSON.parse("{}")
    end

    private def image_json_or_null(client : KrikriDocker::Client, ref : String) : JSON::Any
      image_inspect_json(client, ref)
    rescue ex : KrikriDocker::Errors::DockerAPIError
      # find_image answers None for an image the daemon no longer knows.
      return JSON::Any.new(nil) if ex.status_code == 404
      raise ex
    end

    # `image` is the daemon's own inspect payload for the reference,
    # verbatim - real registers the full dict, not a subset.
    private def image_result(client : KrikriDocker::Client, ref : String, changed : Bool, actions : Array(String)) : PluginResult
      result = PluginResult.new(changed: changed, failed: false, failed_flag: false,
        actions: json_string_array(actions),
        image: image_inspect_json(client, ref))
      result.key_order = KEY_ORDER
      result
    end

    private def absent_result(client : KrikriDocker::Client, api : KrikriDocker::API, full_ref : String, exists : Bool, check_mode : Bool) : PluginResult
      if !exists
        # Real seeds `image` to {} and only ever fills it in on a removal.
        result = PluginResult.new(changed: false, failed: false, failed_flag: false,
          actions: json_string_array([] of String), image: JSON.parse("{}"))
        result.key_order = KEY_ORDER
        return result
      end

      api.images.delete(full_ref, force: true) unless check_mode

      # Real marks the (already emptied) image dict as deleted, in
      # check_mode too - the action and changed: come from the same block.
      result = PluginResult.new(changed: true, failed: false, failed_flag: false,
        actions: json_string_array(["Removed image #{full_ref}"]),
        image: JSON.parse(%({"state": "Deleted"})))
      result.key_order = KEY_ORDER
      result
    end

    private def image_inspect_json(client : KrikriDocker::Client, ref : String) : JSON::Any
      KrikriDocker::API.new(client).images.inspect_json(ref)
    end

    private def json_string_array(values : Array(String)) : JSON::Any
      JSON::Any.new(values.map { |value| JSON::Any.new(value) })
    end

    # Existence check via the raw JSON inspect rather than the typed
    # Image model: we only need a yes/no answer.
    private def image_exists?(client : KrikriDocker::Client, ref : String) : Bool
      !image_id(client, ref).nil?
    end

    # The image's own "Id" field (a "sha256:..." digest) from the raw JSON
    # inspect - same minimal-trust approach as image_exists?. nil if the
    # image doesn't exist.
    #
    # Used for force_source:'s own idempotency re-check - verified
    # against Ansible's own `present()` source: after a forced
    # re-pull, if the image existed BEFORE and its ID is UNCHANGED
    # after, `changed` is reset back to false (`if image and image["Id"]
    # == self.results["image"]["Id"]: self.results["changed"] = False`)
    # - a force_source-triggered pull that resolves to the identical,
    # already-current image is a real no-op, not a "changed" pull.
    private def image_id(client : KrikriDocker::Client, ref : String) : String?
      KrikriDocker::API.new(client).images.inspect_json(ref)["Id"].as_s?
    rescue ex : KrikriDocker::Errors::DockerAPIError
      return nil if ex.status_code == 404
      raise ex
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::DockerImagePlugin.new(config)
plugin.run
