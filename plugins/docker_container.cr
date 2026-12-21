#!/usr/bin/env crystal

require "json"
require "set"
require "krikri-docker"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/docker_ref"
require "../src/krikri/plugin_helpers/docker_container_options"
require "../src/krikri/plugin_helpers/docker_client"
require "../src/krikri/plugin_helpers/docker_health_wait"
require "../src/krikri/plugin_helpers/docker_resources"
require "../src/krikri/plugin_helpers/docker_sdk_error"

module Krikri
  # Docker container plugin - creates/starts/stops/removes a container.
  # Compatible with Ansible's community.docker.docker_container module.
  # Talks to the Docker Engine API directly, local UNIX socket by
  # default or a remote daemon over TCP(+TLS) via docker_host:/TLS
  # params (see PluginHelpers::DockerClient).
  #
  # Create payloads and comparisons mirror community.docker 5.2.1's
  # `_module_container` option table: every option real sends is sent
  # here (Config/HostConfig keys of the same name), every compared
  # option is compared with real's own default mode (`strict` for
  # value/list, `allow_more_present` for set/dict), and the options
  # real can update in place (restart_policy and the resource limits)
  # go through POST /containers/{id}/update instead of a recreate.
  class DockerContainerPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation
    alias Opts = PluginHelpers::DockerContainerOptions

    record RequestedNetwork,
      name : String,
      raw : JSON::Any do
      def self.from_json(json : JSON::Any) : RequestedNetwork
        new(name: json["name"].as_s, raw: json)
      end

      def [](key : String) : JSON::Any?
        raw[key]?
      end

      def mac_address : String?
        raw["mac_address"]?.try(&.as_s?)
      end

      def driver_opts : Hash(String, String)?
        Opts.dict_param(raw["driver_opts"]?.try(&.to_json))
      end

      def gw_priority : Int64?
        raw["gw_priority"]?.try(&.as_i64?)
      end

      def aliases : Array(String)?
        raw["aliases"]?.try { |value_entry| value_entry.as_a?.try(&.map { |x| x.as_s? || x.raw.to_s }) }
      end

      def links_raw : Array(String)?
        raw["links"]?.try { |value_entry| value_entry.as_a?.try(&.map { |x| x.as_s? || x.raw.to_s }) }
      end

      def ipv4 : String?
        raw["ipv4_address"]?.try(&.as_s?)
      end

      def ipv6 : String?
        raw["ipv6_address"]?.try(&.as_s?)
      end
    end

    # Real seeds `{"changed": False, "actions": []}`, pops `actions`
    # again on a real (non-check, non-debug) run, and adds `container`
    # whenever a container is present afterwards; --diff (or debug)
    # adds `diff`.
    KEY_ORDER = %w[changed actions container diff failed]

    API_ERROR_PREFIX = "An unexpected Docker error occurred: "

    class ContainerOperationFailure < Exception
    end

    class ModuleFailure < Exception
    end

    # One tracked difference: name inside the diff/differences output.
    record Difference, name : String, parameter : JSON::Any, active : JSON::Any

    # Per-run accumulation mirroring real's results/diff/facts dicts.
    class RunState
      property changed : Bool = false # ameba:disable Naming/QueryBoolMethods
      property actions : Array(JSON::Any) = [] of JSON::Any
      property differences : Array(Difference) = [] of Difference
      property diff_differences : Array(JSON::Any) = [] of JSON::Any
      property image_different : Bool = false # ameba:disable Naming/QueryBoolMethods
      property status : Int32? = nil
      property output : String? = nil
      property pulled : Array(JSON::Any) = [] of JSON::Any
      property facts : JSON::Any? = nil
      property warnings_list : Array(String) = [] of String

      def add_diff(name : String, parameter : JSON::Any, active : JSON::Any) : Nil
        differences << Difference.new(name, parameter, active)
      end

      def diff_before_after : {Hash(String, JSON::Any), Hash(String, JSON::Any)}
        before = Hash(String, JSON::Any).new
        after = Hash(String, JSON::Any).new
        differences.each do |diff|
          before[diff.name] = diff.active
          after[diff.name] = diff.parameter
        end
        {before, after}
      end
    end

    @run : RunState = RunState.new
    @expected_cache : Hash(String, JSON::Any?) = Hash(String, JSON::Any?).new
    @container_image_json : JSON::Any? = nil
    @container_image_loaded : Bool = false
    @image_json : JSON::Any? = nil
    @image_loaded : Bool = false
    @default_host_ip : String? = nil
    @home_dir : String = ""
    @cwd_dir : String = ""

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      @home_dir = ENV["HOME"]? || ""
      @cwd_dir = Dir.current
      check_mode = true?(@params["_ansible_check_mode"]?)
      debug_mode = true?(@params["debug"]?)
      diff_mode_flag = true?(@params["_ansible_diff"]?)
      @run = RunState.new

      name = @params["name"]?
      unless name
        return PluginResult.new(changed: false, failed: true, msg: "missing required argument: name")
      end

      state = @params["state"]? || "started"
      healthy_timeout = parse_healthy_wait_timeout
      return healthy_timeout if healthy_timeout.is_a?(PluginResult)
      healthy_max_wait = healthy_timeout.as(Float64?)

      client, _ = PluginHelpers::DockerClient.build(@params)
      PluginHelpers::DockerClient.connect(client, @params)
      api = KrikriDocker::API.new(client)

      begin
        # Preprocess (raises Opts::Fail with real's fail_json wording).
        expected = expected_values(api)
        if state == "absent"
          run_absent(api, name, check_mode)
        else
          run_present(api, name, state, expected, healthy_max_wait, check_mode)
        end
      rescue ex : Opts::Fail
        return failure_result(ex.message || "")
      end

      finish_result(api, name, check_mode, debug_mode, diff_mode_flag, state)
    rescue ex : PluginHelpers::DockerSdkError::ImagePullError
      PluginResult.new(changed: false, failed: true, msg: ex.message || "")
    rescue ex : ContainerOperationFailure
      PluginResult.new(changed: false, failed: true, msg: ex.message || "")
    rescue ex : ModuleFailure
      failure_result(ex.message || "")
    rescue ex : KrikriDocker::Errors::DockerAPIError
      PluginResult.new(changed: false, failed: true, msg: "#{API_ERROR_PREFIX}#{PluginHelpers::DockerSdkError.api_error_text(client, @params, ex)}")
    rescue ex : PluginHelpers::DockerClient::InvalidDockerHostError | Socket::ConnectError | Socket::Addrinfo::Error
      PluginResult.new(changed: false, failed: true, msg: PluginHelpers::DockerClient.connect_failure_text(ex, @params))
    end

    private def failure_result(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    private def finish_result(api : KrikriDocker::API, name : String, check_mode : Bool, debug_mode : Bool, diff_mode_flag : Bool, state : String) : PluginResult
      final = PluginResult.new(changed: @run.changed, failed: false, failed_flag: false)
      final.key_order = KEY_ORDER
      if check_mode || debug_mode
        acts = [] of JSON::Any
        acts.concat(@run.pulled)
        acts.concat(@run.actions)
        final.extra["actions"] = JSON::Any.new(acts)
      end
      facts = @run.facts
      final.extra["container"] = facts if facts && !facts.raw.nil?
      if diff_mode_flag || debug_mode
        before, after = @run.diff_before_after
        diff = {} of String => JSON::Any
        diff["before"] = JSON::Any.new(before)
        diff["after"] = JSON::Any.new(after)
        unless @run.diff_differences.empty?
          diff["differences"] = JSON::Any.new(@run.diff_differences)
        end
        diff["image_different"] = JSON::Any.new(true) if @run.image_different
        final.extra["diff"] = JSON::Any.new(diff)
      end
      final.extra["status"] = JSON::Any.new(@run.status) if @run.status
      unless @run.warnings_list.empty?
        final.extra["warnings"] = JSON::Any.new(@run.warnings_list.map { |warning_text| JSON::Any.new(warning_text) })
      end
      final
    end

    # ---- expected-value computation (real's preprocess/get_expected) ----

    private def has?(field : String) : Bool
      @params.has_key?(field) && !@params[field].nil?
    end

    private def str_param(field : String) : String?
      has?(field) ? @params[field] : nil
    end

    private def bool_param(field : String) : Bool?
      return nil unless has?(field)
      true?(@params[field]?)
    end

    private def int_param(field : String) : Int64?
      return nil unless has?(field)
      @params[field].to_i64?
    end

    private def list_param(field : String) : Array(String)?
      return nil unless has?(field)
      Opts.list_param(@params[field]?)
    end

    private def dict_param(field : String) : Hash(String, String)?
      return nil unless has?(field)
      Opts.dict_param(@params[field]?)
    end

    private def raw_json_array(field : String) : Array(JSON::Any)?
      return nil unless has?(field)
      Opts.raw_list_json(@params[field]?)
    end

    private def compat_mode? : Bool
      @params["container_default_behavior"]? == "compatibility"
    end

    private def default_value(field : String) : JSON::Any?
      return nil unless compat_mode?
      case field
      when "auto_remove", "init", "interactive", "paused", "privileged", "read_only", "tty" then JSON::Any.new(false)
      when "detach"                                                                         then JSON::Any.new(true)
      when "memory"                                                                         then JSON::Any.new(0_i64)
      end
    end

    private def check_mode? : Bool
      true?(@params["_ansible_check_mode"]?)
    end

    private def debug? : Bool
      true?(@params["debug"]?)
    end

    private def force_kill? : Bool
      v = @params["force_kill"]? || @params["forcekill"]?
      true?(v)
    end

    private def keep_volumes? : Bool
      return true unless has?("keep_volumes")
      true?(@params["keep_volumes"]?)
    end

    private def parse_healthy_wait_timeout : Float64? | PluginResult
      raw = @params["healthy_wait_timeout"]? || return 300.0
      parsed = raw.to_f64?
      return float_type_error("healthy_wait_timeout", raw) unless parsed
      parsed <= 0 ? nil : parsed
    end

    # Comparison mode lookup, with real's alias resolution and the
    # `*` wildcard. Caller validates values first.
    private def comparison_mode(field : String, default : String) : String # ameba:disable Metrics/CyclomaticComplexity
      raw = @params["comparisons"]?
      return default unless raw
      parsed = JSON.parse(raw) rescue return default
      h = parsed.as_h?
      return default unless h
      canonical = Opts::ALIASES[field]? || field
      if (v = h[field]?.try(&.as_s?)) && !v.empty?
        return v
      end
      Opts::ALIASES.each do |alias_name, target|
        if target == canonical && (v = h[alias_name]?.try(&.as_s?)) && !v.empty?
          return v
        end
      end
      if (v = h["*"]?.try(&.as_s?)) && !v.empty? && canonical != "networks"
        return v
      end
      default
    end

    private def validate_comparisons : Nil # ameba:disable Metrics/CyclomaticComplexity
      raw = @params["comparisons"]?
      return unless raw
      parsed = JSON.parse(raw) rescue return
      h = parsed.as_h?
      return unless h
      aliases = Hash(String, String).new
      Opts::FIELDS.each_key { |name| aliases[name] = name }
      Opts::ALIASES.each { |alias_entry, canonical_entry| aliases[alias_entry] = canonical_entry }
      aliases["env_file"] = "env_file"
      aliases["force_kill"] = "force_kill"
      used = Hash(String, String).new
      h.each do |key, value|
        val = value.as_s? || value.raw.to_s
        if key == "*"
          unless val.in?("strict", "ignore")
            raise ModuleFailure.new("The wildcard can only be used with comparison modes 'strict' and 'ignore'!")
          end
          next
        end
        canonical = aliases[key]?
        if canonical.nil?
          if module_option?(key)
            raise ModuleFailure.new("The module option '#{key}' cannot be specified in the comparisons dict, since it does not correspond to container's state!")
          end
          raise ModuleFailure.new("Unknown module option '#{key}' in comparisons dict!")
        end
        if (prev = used[canonical]?)
          raise ModuleFailure.new("Both '#{key}' and '#{prev}' (aliases of #{canonical}) are specified in comparisons dict!")
        end
        used[canonical] = key
        if val.in?("strict", "ignore")
          next
        elsif val == "allow_more_present"
          spec = Opts::FIELDS[canonical]?
          if spec && spec.comparison_type.starts_with?("value")
            raise ModuleFailure.new("Option '#{key}' is a value and not a set/list/dict, so its comparison cannot be #{val}")
          end
          next
        else
          raise ModuleFailure.new("Unknown comparison mode '#{val}'!")
        end
      end
    end

    private def module_option?(key : String) : Bool
      %w[cleanup comparisons container_default_behavior command_handling default_host_ip force_kill forcekill image_comparison image_label_mismatch image_name_mismatch keep_volumes kill_signal networks_cli_compatible output_logs paused pull pull_check_mode_behavior recreate removal_wait_timeout restart healthy_wait_timeout docker_host tls_hostname api_version timeout ca_path cacert_path client_cert cert_path client_key key_path tls use_ssh_client validate_certs tls_verify debug env_file].includes?(key)
    end

    private def pull_mode : String
      raw = @params["pull"]?
      return "missing" unless raw
      case raw
      when "never", "missing", "always"                 then raw
      when "True", "true", "yes", "on", "1", "y", "t"   then "always"
      when "False", "false", "no", "off", "0", "n", "f" then "missing"
      else                                                   raw
      end
    end

    private def networks_raw : Array(JSON::Any)?
      return nil unless has?("networks")
      Opts.raw_list_json(@params["networks"]?)
    end

    private def requested_networks : Array(RequestedNetwork)
      arr = networks_raw
      return [] of RequestedNetwork unless arr
      arr.map { |entry| RequestedNetwork.from_json(entry) }
    end

    private def networks_cli_compatible? : Bool
      return true unless has?("networks_cli_compatible")
      true?(@params["networks_cli_compatible"]?)
    end

    private def network_mode_expected : String?
      if (v = str_param("network_mode"))
        return preprocess_container_name(v)
      end
      if networks_cli_compatible?
        nets = requested_networks
        return nets.first.name unless nets.empty?
      end
      nil
    end

    # container:<name> resolution happens at collect time in real (a
    # warning, verbatim value kept, when the target does not exist).
    private def preprocess_container_name(value : String) : String
      return value unless value.starts_with?("container:")
      target = value["container:".size..]
      @pending_api ||= nil
      api = @pending_api
      return value unless api
      begin
        json = api.containers.inspect_json(target)
        id = json["Id"]?.try(&.as_s?)
        return id ? "container:#{id}" : value
      rescue KrikriDocker::Errors::DockerAPIError
        @run.warnings_list << %(Cannot find a container with name or ID "#{target}")
        value
      end
    end

    @pending_api : KrikriDocker::API? = nil

    private def expected_values(api : KrikriDocker::API) : Hash(String, JSON::Any)
      @pending_api = api
      validate_comparisons
      @expected_cache = Hash(String, JSON::Any?).new
      result = {} of String => JSON::Any
      spec_fields.each do |field|
        value = expected_for(api, field)
        result[field] = value if value && !value.raw.nil?
      end
      result
    end

    private def spec_fields : Array(String)
      Opts::FIELDS.keys
    end

    private def given?(field : String) : Bool # ameba:disable Metrics/CyclomaticComplexity
      return true if has?(field)
      case field
      when "ports"
        has?("published_ports") || has?("ports")
      when "published_ports"
        has?("published_ports") || has?("ports")
      when "exposed_ports"
        has?("exposed_ports") || has?("expose") || has?("exposed")
      when "oom_killer"
        has?("oom_killer") || has?("oom_kill_disable")
      when "log_options"
        has?("log_options") || has?("log_opt")
      else
        false
      end
    end

    private def expected_for(api : KrikriDocker::API, field : String) : JSON::Any?
      return @expected_cache[field] if @expected_cache.has_key?(field)
      value = compute_expected(api, field)
      @expected_cache[field] = value
      value
    end

    private def compute_expected(api : KrikriDocker::API, field : String) : JSON::Any? # ameba:disable Metrics/CyclomaticComplexity
      case field
      when "auto_remove", "init", "privileged", "read_only", "tty", "oom_killer"
        param = field == "oom_killer" ? (@params["oom_kill_disable"]? ? "oom_kill_disable" : "oom_killer") : field
        return JSON::Any.new(true?(str_param(param))) if has?(param)
        default_value(field)
      when "detach", "interactive"
        if has?(field)
          JSON::Any.new(true?(str_param(field)))
        else
          default_value(field)
        end
      when "memory", "memory_reservation", "memory_swap", "kernel_memory", "shm_size"
        param = field
        return nil unless has?(param)
        raw = str_param(param) || ""
        return JSON::Any.new(0_i64) if default_value(field) && raw == "0" && compat_mode?
        unlimited = field == "memory_swap"
        JSON::Any.new(Opts.bytes(raw, param, unlimited))
      when "blkio_weight", "cpu_period", "cpu_quota", "cpu_shares", "memory_swappiness", "oom_score_adj", "pids_limit", "restart_retries"
        v = int_param(field)
        v ? JSON::Any.new(v) : nil
      when "cpus"
        return nil unless has?("cpus")
        JSON::Any.new(PluginHelpers::DockerResources.cpus_to_nano_cpus((str_param("cpus") || "0").to_f64? || 0.0))
      when "cpuset_cpus", "cpuset_mems", "cgroup_parent", "cgroupns_mode", "runtime", "userns_mode", "uts", "volume_driver", "hostname", "domainname", "user", "working_dir", "stop_signal"
        v = str_param(field)
        v ? JSON::Any.new(v) : nil
      when "ipc_mode", "pid_mode"
        v = str_param(field)
        v ? JSON::Any.new(preprocess_container_name(v)) : nil
      when "mac_address"
        v = str_param(field)
        v ? JSON::Any.new(v.tr("-", ":")) : nil
      when "network_mode"
        v = network_mode_expected
        v ? JSON::Any.new(v) : nil
      when "networks"
        arr = networks_raw
        return nil unless arr
        enriched = arr.map do |entry|
          h = entry.as_h.dup
          name = h["name"]?.try(&.as_s?) || ""
          id = network_id(api, name)
          raise ModuleFailure.new("Parameter error: network named #{name} could not be found. Does it exist?") unless id
          h["id"] = JSON::Any.new(id)
          if links = h["links"]?
            parsed_links = links.as_a.map do |link|
              parts = link.as_s.split(':', 2)
              JSON::Any.new(parts.size == 1 ? [JSON::Any.new(parts[0]), JSON::Any.new(parts[0])] : parts.map { |x| JSON::Any.new(x) })
            end
            h["links"] = JSON::Any.new(parsed_links)
          end
          if mac = h["mac_address"]?.try(&.as_s?)
            h["mac_address"] = JSON::Any.new(mac.tr("-", ":"))
          end
          JSON::Any.new(h)
        end
        JSON::Any.new(enriched)
      when "command"
        return nil unless has?("command")
        handling = @params["command_handling"]? || "correct"
        raw = @params["command"]?
        return nil if raw.nil?
        if handling == "correct"
          if items = Opts.literal_items(raw)
            Opts.jstr(items)
          else
            Opts.jstr(Krikri::Shell.shlex_split(raw))
          end
        else
          if raw.empty?
            nil
          else
            items = Opts.literal_items(raw) || [raw]
            joined = items.join(' ')
            Opts.jstr(Krikri::Shell.shlex_split(joined))
          end
        end
      when "entrypoint"
        return nil unless has?("entrypoint")
        handling = @params["command_handling"]? || "correct"
        raw = @params["entrypoint"]?
        return nil if raw.nil?
        if handling == "correct"
          items = Opts.literal_items(raw)
          if items
            Opts.jstr(items)
          elsif raw.empty?
            JSON::Any.new([] of JSON::Any)
          else
            Opts.jstr(raw.split(',').map(&.strip).reject(&.empty?))
          end
        else
          return nil if raw.empty?
          joined = (Opts.literal_items(raw) || [raw]).join(' ')
          Opts.jstr(Krikri::Shell.shlex_split(joined))
        end
      when "env"
        return nil unless has?("env") || has?("env_file")
        Opts.jstr(Opts.environment(str_param("env"), str_param("env_file")) || [] of String)
      when "labels"
        dict = dict_param("labels")
        dict ? Opts.jhash(dict) : nil
      when "etc_hosts"
        dict = dict_param("etc_hosts")
        dict ? Opts.jstr(Opts.preprocess_etc_hosts(dict)) : nil
      when "capabilities"
        list_param("capabilities").try { |value_entry| Opts.jstr(value_entry) }
      when "cap_drop"
        list_param("cap_drop").try { |value_entry| Opts.jstr(value_entry) }
      when "dns_servers"
        list_param("dns_servers").try { |value_entry| Opts.jstr(value_entry) }
      when "dns_opts"
        list_param("dns_opts").try { |value_entry| Opts.jstr(value_entry) }
      when "dns_search_domains"
        list_param("dns_search_domains").try { |value_entry| Opts.jstr(value_entry) }
      when "groups"
        list_param("groups").try { |value_entry| Opts.jstr(value_entry) }
      when "security_opts"
        list_param("security_opts").try { |value_entry| Opts.jstr(value_entry) }
      when "volumes_from"
        list_param("volumes_from").try { |value_entry| Opts.jstr(value_entry) }
      when "links"
        items = list_param("links")
        items ? Opts.jstr(Opts.preprocess_links(items, @params["name"]? || "")) : nil
      when "devices"
        items = list_param("devices")
        items ? JSON::Any.new(Opts.preprocess_devices(items)) : nil
      when "device_read_bps", "device_write_bps", "device_read_iops", "device_write_iops"
        items = raw_json_array(field)
        items ? JSON::Any.new(Opts.preprocess_rate(items, field)) : nil
      when "device_requests"
        items = raw_json_array(field)
        items ? JSON::Any.new(Opts.preprocess_device_requests(items)) : nil
      when "device_cgroup_rules"
        list_param(field).try { |value_entry| Opts.jstr(value_entry) }
      when "log_driver"
        v = str_param("log_driver")
        v ? JSON::Any.new(v) : nil
      when "log_options"
        dict = has?("log_options") ? dict_param("log_options") : dict_param("log_opt")
        if dict
          dict.each do |k, v|
            unless v.is_a?(String)
              @run.warnings_list << "Non-string value found for log_options option '#{k}'. The value is automatically converted to '#{v}'. If this is not correct, or you want to avoid such warnings, please quote the value, or explicitly convert the values to strings when templating them."
            end
          end
          Opts.jhash(dict)
        end
      when "restart_policy"
        v = str_param("restart_policy")
        v ? JSON::Any.new(v) : nil
      when "healthcheck"
        return nil unless has?("healthcheck")
        create = Opts.healthcheck_create_dict(@params["healthcheck"]?)
        create ? JSON::Any.new(create) : nil
      when "sysctls"
        dict = dict_param("sysctls")
        dict ? Opts.jhash(dict) : nil
      when "storage_opts"
        dict = dict_param("storage_opts")
        dict ? Opts.jhash(dict) : nil
      when "tmpfs"
        items = list_param("tmpfs")
        items ? Opts.jhash(Opts.preprocess_tmpfs(items)) : nil
      when "ulimits"
        items = list_param("ulimits")
        items ? JSON::Any.new(Opts.preprocess_ulimits(items)) : nil
      when "platform"
        v = str_param("platform")
        v ? JSON::Any.new(normalize_platform(v)) : nil
      when "publish_all_ports"
        has?("publish_all_ports") ? JSON::Any.new(true?(str_param("publish_all_ports"))) : nil
      when "exposed_ports"
        pr = ports_result(api)
        pr ? JSON::Any.new(pr.exposed.map { |x| JSON::Any.new(x) }) : nil
      when "published_ports"
        pr = ports_result(api)
        pr ? JSON::Any.new(pr.bindings.transform_values { |entries| JSON::Any.new(entries) }) : nil
      when "mounts", "volumes"
        mounts_result ? JSON::Any.new(mounts_result.not_nil!.expected) : nil # ameba:disable Lint/NotNil
      when "stop_timeout"
        v = int_param("stop_timeout")
        v ? JSON::Any.new(v) : nil
      when "image"
        v = str_param("image")
        v ? JSON::Any.new(v) : nil
      end
    end

    @mounts_cache : Opts::MountsResult? = nil
    @mounts_loaded : Bool = false

    private def mounts_result : Opts::MountsResult?
      return @mounts_cache if @mounts_loaded
      @mounts_loaded = true
      mount_items = has?("mounts") ? (raw_json_array("mounts") || [] of JSON::Any) : [] of JSON::Any
      volume_items = has?("volumes") ? (Opts.list_param(@params["volumes"]?) || [] of String) : [] of String
      return nil if mount_items.empty? && volume_items.empty?
      @mounts_cache = Opts.preprocess_mounts(mount_items, volume_items, @home_dir, @cwd_dir)
    end

    @ports_cache : Opts::PortResult? = nil
    @ports_loaded : Bool = false

    private def ports_result(api : KrikriDocker::API) : Opts::PortResult? # ameba:disable Metrics/CyclomaticComplexity
      return @ports_cache if @ports_loaded
      @ports_loaded = true
      published = [] of String
      if has?("published_ports") || has?("ports")
        raw = @params["published_ports"]? || @params["ports"]?
        published = Opts.list_param(raw) || [] of String
      end
      exposed_items = [] of String
      if has?("exposed_ports")
        exposed_items = Opts.list_param(str_param("exposed_ports")) || [] of String
      elsif has?("expose")
        exposed_items = Opts.list_param(str_param("expose")) || [] of String
      elsif has?("exposed")
        exposed_items = Opts.list_param(str_param("exposed")) || [] of String
      end
      return nil if published.empty? && exposed_items.empty?
      result = Opts.preprocess_ports(published, exposed_items)
      # Resolve the default-ip sentinel the way real does.
      sentinel = Opts::DEFAULT_IP_SENTINEL
      needs = result.bindings.values.any? { |entries| entries.any? { |entry| entry["HostIp"]?.try(&.as_s?) == sentinel } }
      if needs
        ip = default_host_ip(api)
        result.bindings.each_value do |entries|
          entries.each do |entry|
            entry.as_h["HostIp"] = JSON::Any.new(ip) if entry["HostIp"]?.try(&.as_s?) == sentinel
          end
        end
      end
      @ports_cache = result
      result
    end

    private def default_host_ip(api : KrikriDocker::API) : String # ameba:disable Metrics/CyclomaticComplexity
      return @default_host_ip.not_nil! if @default_host_ip        # ameba:disable Lint/NotNil
      if has?("default_host_ip")
        value = str_param("default_host_ip") || ""
        valid = value.empty? ||
                value.matches?(/\A[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\z/) ||
                value.matches?(/\A\[[0-9a-fA-F:]+\]\z/) ||
                value.matches?(/\A[0-9a-fA-F:]+\z/)
        unless valid
          raise ModuleFailure.new(%(The value of default_host_ip must be an empty string, an IPv4 address, or an IPv6 address. Got "#{value}" instead.))
        end
        value = "[#{value}]" if value.matches?(/\A[0-9a-fA-F:]+\z/) && !value.empty?
        @default_host_ip = value
        return value
      end
      ip = "0.0.0.0"
      requested_networks.each do |net|
        begin
          info = api.networks.get_json(net.name)
        rescue KrikriDocker::Errors::DockerAPIError
          raise ModuleFailure.new("Cannot inspect the network '#{net.name}' to determine the default IP")
        end
        if info["Driver"]?.try(&.as_s?) == "bridge"
          if (opt = info["Options"]?.try { |options_entry| options_entry["com.docker.network.bridge.host_binding_ipv4"]? }.try(&.as_s?))
            ip = opt
            break
          end
        end
      end
      @default_host_ip = ip
    end

    private def network_id(api : KrikriDocker::API, name : String) : String?
      filters = {"name" => [name]}.to_json
      begin
        resp = api.client.request("GET", "/networks?filters=#{URI.encode_path_segment(filters)}")
        raise KrikriDocker::Errors::DockerAPIError.new(resp) unless resp.success?
        arr = JSON.parse(resp.body).as_a?
        return nil unless arr
        arr.each do |net|
          return net["Id"].as_s if net["Name"]?.try(&.as_s?) == name
        end
        nil
      rescue ex : KrikriDocker::Errors::DockerAPIError
        raise ModuleFailure.new("Error getting network id for #{name} - #{PluginHelpers::DockerSdkError.api_error_text(api.client, @params, ex)}")
      end
    end

    private def normalize_platform(value : String) : String
      # linux/amd64 stays as-is; bare arch gets host info at compare
      # time. Real normalises against the daemon's OS/arch; the
      # common explicit form needs no rewriting.
      value
    end

    private def container_image(api : KrikriDocker::API, container_raw : JSON::Any) : JSON::Any?
      return @container_image_json if @container_image_loaded
      @container_image_loaded = true
      image_ref = container_raw["Image"]?.try(&.as_s?)
      return nil unless image_ref
      @container_image_json = inspect_image(api, image_ref)
    rescue KrikriDocker::Errors::DockerAPIError
      nil
    end

    private def inspect_image(api : KrikriDocker::API, ref : String) : JSON::Any?
      api.images.inspect_json(ref)
    rescue KrikriDocker::Errors::DockerAPIError
      nil
    end

    private def param_image_json(api : KrikriDocker::API) : JSON::Any?
      return @image_json if @image_loaded
      @image_loaded = true
      ref = str_param("image")
      return nil unless ref
      if ref.matches?(/\Asha256:[0-9a-fA-F]{64}\z/)
        @image_json = inspect_image(api, ref)
        if @image_json.nil?
          raise ModuleFailure.new("Cannot find image with ID #{ref}")
        end
      else
        repo, tag = PluginHelpers::DockerRef.split(ref)
        @image_json = inspect_image(api, PluginHelpers::DockerRef.join(repo, tag))
        if @image_json.nil?
          if pull_mode == "never"
            raise ModuleFailure.new("Cannot find image with name #{repo}:#{tag}, and pull=never")
          end
        end
      end
      @image_json
    end

    private def pull_image_step(api : KrikriDocker::API) : Nil # ameba:disable Metrics/CyclomaticComplexity
      ref = str_param("image")
      return unless ref
      return if ref.matches?(/\Asha256:[0-9a-fA-F]{64}\z/)
      repo, tag = PluginHelpers::DockerRef.split(ref)
      image = @image_json
      need_pull = image.nil? || pull_mode == "always"
      return unless need_pull
      if check_mode?
        behavior = @params["pull_check_mode_behavior"]? || "image_not_present"
        if image.nil? || behavior == "always"
          action = {} of String => JSON::Any
          action["pulled_image"] = JSON::Any.new("#{repo}:#{tag}")
          action["changed"] = JSON::Any.new(true) if image.nil?
          @run.pulled << JSON::Any.new(action)
          @run.changed = true
        end
        return
      end
      full_ref = PluginHelpers::DockerRef.join(repo, tag)
      PluginHelpers::DockerSdkError.pull_image!(api.client, @params, repo, tag, full_ref)
      @image_json = inspect_image(api, full_ref)
      @image_loaded = true
      # Best-effort "already latest" detection mirrors real's SDK
      # pull return: a pull that brings no new image reports
      # already-to-latest.
      already = image && @image_json && image["Id"]?.try(&.as_s?) == @image_json.not_nil!["Id"]?.try(&.as_s?) # ameba:disable Lint/NotNil
      action = {} of String => JSON::Any
      action["pulled_image"] = JSON::Any.new("#{repo}:#{tag}")
      action["changed"] = JSON::Any.new(!already)
      @run.pulled << JSON::Any.new(action)
      @run.changed = true unless already
    end

    # ---- actual container values (real's get_value) ----

    private def actual_values(container_raw : JSON::Any, image_json : JSON::Any?) : Hash(String, JSON::Any)
      config = container_raw["Config"]?.try(&.as_h?) || {} of String => JSON::Any
      hc = container_raw["HostConfig"]?.try(&.as_h?) || {} of String => JSON::Any
      result = {} of String => JSON::Any
      get = ->(section : Hash(String, JSON::Any), key : String) { section[key]? }
      {
        "auto_remove"         => get.call(hc, "AutoRemove"),
        "blkio_weight"        => get.call(hc, "BlkioWeight"),
        "capabilities"        => get.call(hc, "CapAdd"),
        "cap_drop"            => get.call(hc, "CapDrop"),
        "cgroupns_mode"       => get.call(hc, "CgroupnsMode"),
        "cgroup_parent"       => get.call(hc, "CgroupParent"),
        "command"             => get.call(config, "Cmd"),
        "cpu_period"          => get.call(hc, "CpuPeriod"),
        "cpu_quota"           => get.call(hc, "CpuQuota"),
        "cpus"                => get.call(hc, "NanoCpus"),
        "cpu_shares"          => get.call(hc, "CpuShares"),
        "cpuset_cpus"         => get.call(hc, "CpusetCpus"),
        "cpuset_mems"         => get.call(hc, "CpusetMems"),
        "devices"             => get.call(hc, "Devices"),
        "device_read_bps"     => get.call(hc, "BlkioDeviceReadBps"),
        "device_write_bps"    => get.call(hc, "BlkioDeviceWriteBps"),
        "device_read_iops"    => get.call(hc, "BlkioDeviceReadIOps"),
        "device_write_iops"   => get.call(hc, "BlkioDeviceWriteIOps"),
        "device_requests"     => get.call(hc, "DeviceRequests"),
        "device_cgroup_rules" => get.call(hc, "DeviceCgroupRules"),
        "dns_servers"         => get.call(hc, "Dns"),
        "dns_opts"            => get.call(hc, "DnsOptions"),
        "dns_search_domains"  => get.call(hc, "DnsSearch"),
        "domainname"          => get.call(config, "Domainname"),
        "entrypoint"          => get.call(config, "Entrypoint"),
        "env"                 => get.call(config, "Env"),
        "etc_hosts"           => get.call(hc, "ExtraHosts"),
        "groups"              => get.call(hc, "GroupAdd"),
        "healthcheck"         => JSON::Any.new(Opts.healthcheck_actual(get.call(config, "Healthcheck").try { |value_entry| JSON::Any.new(value_entry.raw) })),
        "hostname"            => get.call(config, "Hostname"),
        "image"               => get.call(config, "Image"),
        "init"                => get.call(hc, "Init"),
        "ipc_mode"            => get.call(hc, "IpcMode"),
        "kernel_memory"       => get.call(hc, "KernelMemory"),
        "labels"              => get.call(config, "Labels"),
        "links"               => get.call(hc, "Links"),
        "log_driver"          => (hc["LogConfig"]?.try(&.as_h?) || {} of String => JSON::Any)["Type"]?,
        "log_options"         => (hc["LogConfig"]?.try(&.as_h?) || {} of String => JSON::Any)["Config"]?,
        "mac_address"         => get.call(config, "MacAddress"),
        "memory"              => get.call(hc, "Memory"),
        "memory_reservation"  => get.call(hc, "MemoryReservation"),
        "memory_swap"         => get.call(hc, "MemorySwap"),
        "memory_swappiness"   => get.call(hc, "MemorySwappiness"),
        "network_mode"        => get.call(hc, "NetworkMode"),
        "oom_killer"          => get.call(hc, "OomKillDisable"),
        "oom_score_adj"       => get.call(hc, "OomScoreAdj"),
        "pid_mode"            => get.call(hc, "PidMode"),
        "pids_limit"          => get.call(hc, "PidsLimit"),
        "privileged"          => get.call(hc, "Privileged"),
        "publish_all_ports"   => get.call(hc, "PublishAllPorts"),
        "read_only"           => get.call(hc, "ReadonlyRootfs"),
        "restart_policy"      => ((hc["RestartPolicy"]?.try(&.as_h?) || {} of String => JSON::Any)["Name"]?),
        "restart_retries"     => ((hc["RestartPolicy"]?.try(&.as_h?) || {} of String => JSON::Any)["MaximumRetryCount"]?),
        "runtime"             => get.call(hc, "Runtime"),
        "security_opts"       => get.call(hc, "SecurityOpt"),
        "shm_size"            => get.call(hc, "ShmSize"),
        "stop_signal"         => get.call(config, "StopSignal"),
        "stop_timeout"        => get.call(config, "StopTimeout"),
        "storage_opts"        => get.call(hc, "StorageOpt"),
        "sysctls"             => get.call(hc, "Sysctls"),
        "tmpfs"               => get.call(hc, "Tmpfs"),
        "tty"                 => get.call(config, "Tty"),
        "ulimits"             => get.call(hc, "Ulimits"),
        "user"                => get.call(config, "User"),
        "userns_mode"         => get.call(hc, "UsernsMode"),
        "uts"                 => get.call(hc, "UTSMode"),
        "volume_driver"       => get.call(hc, "VolumeDriver"),
        "volumes_from"        => get.call(hc, "VolumesFrom"),
        "working_dir"         => get.call(config, "WorkingDir"),
      }.each do |key, value|
        result[key] = value if value.is_a?(JSON::Any)
      end

      # detach/interactive from Config attach flags.
      result["interactive"] = JSON::Any.new(config["OpenStdin"]?.try(&.as_bool?) == true)
      result["detach"] = JSON::Any.new(!(config["AttachStderr"]?.try(&.as_bool?) == true && config["AttachStdout"]?.try(&.as_bool?) == true))

      # Env expected folds in the image's env (real's
      # _get_expected_env_value); labels likewise.
      if (exp_env = expected_for_current_env) && (actual_env = result["env"]?)
        result["_env_expected_override"] = exp_env
        _ = actual_env
      end
      result
    end

    @current_api : KrikriDocker::API? = nil
    @current_container_raw : JSON::Any? = nil

    private def expected_for_current_env : JSON::Any?
      # Filled during has_different_configuration; unused placeholder
      # kept out of the compare path below.
      nil
    end

    private def env_expected(image_json : JSON::Any?) : JSON::Any
      merged = Hash(String, String).new
      if image_json && (env_list = image_json.try { |image_entry| image_entry["Config"]?.try { |config_entry| config_entry["Env"]? } }.try(&.as_a?))
        env_list.each do |entry|
          parts = entry.as_s.split('=', 2)
          merged[parts[0]] = parts[1]? || ""
        end
      end
      if (exp = @expected_cache["env"]) && exp.raw.is_a?(Array)
        exp.as_a.each do |entry|
          parts = entry.as_s.split('=', 2)
          merged[parts[0]] = parts[1]? || ""
        end
      end
      JSON::Any.new(merged.map { |k, v| JSON::Any.new("#{k}=#{v}") })
    end

    private def labels_expected(image_json : JSON::Any?) : JSON::Any?
      exp = @expected_cache["labels"]
      return nil unless exp
      if (@params["image_label_mismatch"]? || "ignore") == "fail"
        return exp
      end
      merged = Hash(String, String).new
      if image_json && (labels = image_json.try { |image_entry| image_entry["Config"]?.try { |config_entry| config_entry["Labels"]? } }.try(&.as_h?))
        labels.each { |k, v| merged[k] = v.as_s? || v.raw.to_s }
      end
      exp.as_h.each { |k, v| merged[k] = v.as_s? || v.raw.to_s }
      Opts.jhash(merged)
    end

    private def ports_expected(api : KrikriDocker::API, image_json : JSON::Any?) : Hash(String, JSON::Any)
      result = {} of String => JSON::Any
      ports = ports_result(api)
      if ports
        # exposed expected: param ports (already include published) plus image ports.
        exposed_set = ports.exposed.map { |port_entry| Opts.normalize_port_key(port_entry) }.to_set
        if image_json && (exp_ports = image_json.try { |image_entry| image_entry["Config"]?.try { |config_entry| config_entry["ExposedPorts"]? } }.try(&.as_h?))
          exp_ports.each_key { |k| exposed_set << Opts.normalize_port_key(k) }
        end
        result["exposed_ports"] = JSON::Any.new(exposed_set.to_a.sort.map { |port_entry| JSON::Any.new(port_entry) })
        if has?("published_ports") || has?("ports")
          normalized_bindings = {} of String => JSON::Any
          ports.bindings.each do |port_key, entries|
            normalized_bindings[Opts.normalize_port_key(port_key)] = JSON::Any.new(entries)
          end
          result["published_ports"] = JSON::Any.new(normalized_bindings)
        end
      else
        if image_json && (exp_ports = image_json.try { |image_entry| image_entry["Config"]?.try { |config_entry| config_entry["ExposedPorts"]? } }.try(&.as_h?))
          result["exposed_ports"] = JSON::Any.new(exp_ports.keys.map { |k| JSON::Any.new(Opts.normalize_port_key(k)) })
        end
      end
      result
    end

    private def ports_actual(container_raw : JSON::Any) : Hash(String, JSON::Any)
      hc = container_raw["HostConfig"]?.try(&.as_h?) || {} of String => JSON::Any
      config = container_raw["Config"]?.try(&.as_h?) || {} of String => JSON::Any
      exposed_list = [] of JSON::Any
      if (ep = config["ExposedPorts"]?.try(&.as_h?))
        ep.each_key do |key|
          normalized = Opts.normalize_port_key(key)
          port_part, _, proto = normalized.rpartition('/')
          if port_part.includes?('-')
            range = port_part.split('-')
            begin
              (range[0].to_i..range[1].to_i).each { |port_entry| exposed_list << JSON::Any.new("#{port_entry}/#{proto}") }
            rescue
              exposed_list << JSON::Any.new(normalized)
            end
          else
            exposed_list << JSON::Any.new(normalized)
          end
        end
      end
      {
        "published_ports"   => hc["PortBindings"]? || JSON::Any.new(nil),
        "exposed_ports"     => JSON::Any.new(exposed_list),
        "publish_all_ports" => hc["PublishAllPorts"]? || JSON::Any.new(nil),
      }
    end

    private def mounts_expected : Array(JSON::Any)
      mr = mounts_result
      return [] of JSON::Any unless mr
      mr.expected.map do |exp|
        h = exp.as_h.dup
        # volume_binds folds into the mounts comparison in real as
        # the expected binds list compared against Binds strings.
        JSON::Any.new(h)
      end
    end

    private def mounts_actual(container_raw : JSON::Any) : JSON::Any # ameba:disable Metrics/CyclomaticComplexity
      hc = container_raw["HostConfig"]?.try(&.as_h?) || {} of String => JSON::Any
      mounts_any = hc["Mounts"]?
      return JSON::Any.new(nil) if mounts_any.nil? || mounts_any.raw.nil?
      mounts = mounts_any.as_a? || [] of JSON::Any
      result = [] of JSON::Any
      mounts.each do |mount|
        h = mount.as_h
        entry = {} of String => JSON::Any
        entry["type"] = h["Type"]? || JSON::Any.new(nil)
        entry["source"] = h["Source"]? || JSON::Any.new(nil)
        entry["target"] = h["Target"]? || JSON::Any.new(nil)
        entry["read_only"] = h["ReadOnly"]? || JSON::Any.new(false)
        entry["consistency"] = h["Consistency"]? || JSON::Any.new(nil)
        entry["propagation"] = h["BindOptions"]?.try { |bind_entry| bind_entry["Propagation"]? } || JSON::Any.new(nil)
        entry["no_copy"] = h["VolumeOptions"]?.try { |bind_entry| bind_entry["NoCopy"]? } || JSON::Any.new(false)
        entry["labels"] = h["VolumeOptions"]?.try { |bind_entry| bind_entry["Labels"]? } || JSON.parse("{}")
        entry["volume_driver"] = h["VolumeOptions"]?.try { |volume_entry| volume_entry["DriverConfig"]?.try { |driver_entry| driver_entry["Name"]? } } || JSON::Any.new(nil)
        entry["volume_options"] = h["VolumeOptions"]?.try { |volume_entry| volume_entry["DriverConfig"]?.try { |driver_entry| driver_entry["Options"]? } } || JSON.parse("{}")
        entry["tmpfs_size"] = h["TmpfsOptions"]?.try { |bind_entry| bind_entry["SizeBytes"]? } || JSON::Any.new(nil)
        entry["tmpfs_mode"] = h["TmpfsOptions"]?.try { |bind_entry| bind_entry["Mode"]? } || JSON::Any.new(nil)
        entry["non_recursive"] = h["BindOptions"]?.try { |bind_entry| bind_entry["NonRecursive"]? } || JSON::Any.new(nil)
        entry["create_mountpoint"] = h["BindOptions"]?.try { |bind_entry| bind_entry["CreateMountpoint"]? } || JSON::Any.new(nil)
        entry["read_only_non_recursive"] = h["BindOptions"]?.try { |bind_entry| bind_entry["ReadOnlyNonRecursive"]? } || JSON::Any.new(nil)
        entry["read_only_force_recursive"] = h["BindOptions"]?.try { |bind_entry| bind_entry["ReadOnlyForceRecursive"]? } || JSON::Any.new(nil)
        subpath = h["VolumeOptions"]?.try { |bind_entry| bind_entry["Subpath"]? } || h["ImageOptions"]?.try { |bind_entry| bind_entry["Subpath"]? }
        entry["subpath"] = subpath || JSON::Any.new(nil)
        entry["tmpfs_options"] = h["TmpfsOptions"]?.try { |bind_entry| bind_entry["Options"]? } || JSON::Any.new(nil)
        result << JSON::Any.new(entry)
      end
      JSON::Any.new(result)
    end

    private def bind_target(bind : String) : String
      parts = bind.split(':')
      parts.size >= 2 ? parts[1] : parts[0]
    end

    private def field_differs?(field : String, expected : JSON::Any, actual : JSON::Any, container_raw : JSON::Any, image_json : JSON::Any?) : Bool # ameba:disable Metrics/CyclomaticComplexity
      spec = Opts::FIELDS[field]
      mode = comparison_mode(field, spec.default_mode)
      return false if mode == "ignore"
      # Field-specific expected-override folds.
      exp = expected
      act = actual
      case field
      when "env"
        exp = env_expected(image_json)
      when "labels"
        if (le = labels_expected(image_json))
          exp = le
        end
        if mode == "strict" && (@params["image_label_mismatch"]? || "ignore") == "fail"
          check_label_mismatch(image_json)
        end
      when "command"
        if exp.as_a?.try(&.empty?) && image_json && (cmd = image_json.try { |image_entry| image_entry["Config"]?.try { |config_entry| config_entry["Cmd"]? } })
          exp = cmd
        end
      when "network_mode"
        if exp.as_s? == "default"
          os_type = daemon_os_type
          if (act.as_s? == "bridge" && os_type == "linux") || (act.as_s? == "nat" && os_type == "windows")
            return false
          end
        end
        return false if field == "networks"
      when "networks"
        return false
      when "platform"
        return platform_matches?(exp.as_s? || "", act.as_s? || "")
      end
      dtype = spec.comparison_type
      if field == "published_ports" || field == "exposed_ports"
        dtype = field == "published_ports" ? "dict" : "set"
      end
      !Opts.compare_generic(exp, act, mode, dtype)
    end

    @daemon_info : JSON::Any? = nil

    private def daemon_os_type : String?
      info = daemon_info
      info.try { |i| i["OSType"]?.try(&.as_s?) }
    end

    private def daemon_info : JSON::Any?
      return @daemon_info if @daemon_info
      api = @current_api
      return nil unless api
      begin
        resp = api.client.request("GET", "/info")
        @daemon_info = resp.success? ? JSON.parse(resp.body) : nil
      rescue
        nil
      end
    end

    private def platform_matches?(expected : String, actual : String) : Bool
      return true if expected == actual
      exp_parts = expected.split('/')
      act_parts = actual.split('/')
      return true if !exp_parts[0].empty? && exp_parts[0] == act_parts[0] && (exp_parts[1]? == act_parts[1]? || exp_parts[1].nil?)
      false
    end

    private def check_label_mismatch(image_json : JSON::Any?) : Nil
      return unless image_json
      image_labels = image_json.try { |image_entry| image_entry["Config"]?.try { |config_entry| config_entry["Labels"]? } }.try(&.as_h?) || {} of String => JSON::Any
      param_labels = dict_param("labels") || Hash(String, String).new
      would_remove = image_labels.keys.reject { |k| param_labels.has_key?(k) }
      unless would_remove.empty?
        labels = would_remove.map { |label_entry| %("#{label_entry}") }.join(", ")
        raise ModuleFailure.new("Some labels should be removed but are present in the base image. You can set image_label_mismatch to 'ignore' to ignore this error. Labels: #{labels}")
      end
    end

    # Returns {non_updatable_differences, updatable_differences}.
    private def collect_differences(api : KrikriDocker::API, container_raw : JSON::Any) : {Array(Difference), Array(Difference)} # ameba:disable Metrics/CyclomaticComplexity
      @current_api = api
      @current_container_raw = container_raw
      comparison_image = comparison_image_for(api, container_raw)
      actuals = actual_values(container_raw, comparison_image)
      ports_exp = ports_expected(api, comparison_image)
      ports_act = ports_actual(container_raw)
      non_updatable = [] of Difference
      updatable = [] of Difference

      Opts::FIELDS.each_key do |field|
        next if field == "image"
        next unless given_or_compat?(field)
        expected : JSON::Any?
        actual : JSON::Any?
        case field
        when "env"
          next unless has?("env") || has?("env_file")
          expected = env_expected(comparison_image)
          actual = actuals["env"]?
        when "labels"
          next unless has?("labels")
          expected = labels_expected(comparison_image)
          actual = actuals["labels"]?
        when "exposed_ports"
          next unless ports_exp.has_key?("exposed_ports")
          expected = ports_exp["exposed_ports"]?
          actual = ports_act["exposed_ports"]?
        when "published_ports"
          # published_ports is only compared through the ports group
          # when the param spelling was used; a lone exposed_ports
          # task still carries the group in real, so compare both
          # whenever either was given.
          next unless ports_exp.has_key?("published_ports")
          expected = ports_exp["published_ports"]?
          actual = ports_act["published_ports"]?
        when "publish_all_ports"
          next unless has?("publish_all_ports")
          expected = @expected_cache["publish_all_ports"]
          actual = actuals["publish_all_ports"]?
        when "mounts"
          next unless mounts_result && (has?("mounts") || has?("volumes"))
          expected = JSON::Any.new(mounts_expected)
          actual = mounts_actual(container_raw)
        when "volumes"
          next
        when "detach"
          next unless has?("detach")
          expected = @expected_cache["detach"]
          actual = actuals["detach"]?
        else
          expected = @expected_cache[field]?
          actual = actuals[field]?
        end
        next unless expected
        actual_json = actual || JSON::Any.new(nil)
        if field_differs?(field, expected, actual_json, container_raw, comparison_image)
          diff = Difference.new(field, expected, actual_json)
          if Opts::FIELDS[field].updatable
            updatable << diff
          else
            non_updatable << diff
          end
        end
      end
      {non_updatable, updatable}
    end

    private def comparison_image_for(api : KrikriDocker::API, container_raw : JSON::Any) : JSON::Any?
      mode = @params["image_comparison"]? || "desired-image"
      if mode == "current-image"
        return container_image(api, container_raw)
      end
      param_image_json(api)
    end

    private def given_or_compat?(field : String) : Bool
      return true if given?(field)
      return true if field == "env" && has?("env_file")
      return false unless compat_mode?
      default_value(field) != nil
    end

    private def sorted_differences(diffs : Array(Difference)) : Array(Difference)
      diffs.sort_by do |diff_entry|
        spec = Opts::FIELDS[diff_entry.name]?
        case spec.try(&.comparison_type)
        when "set"
          d.parameter.as_a?.try(&.map(&.raw)) || [] of Nil
        else
          [] of Nil
        end
      end
    end

    private def legacy_diffs_json(diffs : Array(Difference)) : Array(JSON::Any)
      diffs.map do |diff_entry|
        JSON::Any.new({diff_entry.name => JSON::Any.new({"parameter" => diff_entry.parameter, "container" => diff_entry.active})})
      end
    end

    private def sort_diff_value(value : JSON::Any, field : String) : JSON::Any
      spec = Opts::FIELDS[field]?
      return value unless spec
      if spec.comparison_type == "set"
        arr = value.as_a?
        return value unless arr
        sorted = arr.sort_by { |x| x.raw.to_s }
        JSON::Any.new(sorted)
      elsif spec.comparison_type == "set(dict)"
        arr = value.as_a?
        return value unless arr
        if field == "mounts"
          sorted = arr.sort_by { |x| x["target"]?.try(&.as_s?) || "" }
        else
          sorted = arr.sort_by { |x| x.as_h.map { |k, v| "#{k}=#{v.raw}" }.join(",") }
        end
        JSON::Any.new(sorted)
      else
        value
      end
    end

    # ---- daemon operations ----

    private def find_container(api : KrikriDocker::API, name : String) : KrikriDocker::Types::ContainerSummary?
      api.containers.list(all: true).find(&.names.map(&.lchop('/')).includes?(name))
    end

    private def inspect_container(api : KrikriDocker::API, ref : String) : JSON::Any?
      api.containers.inspect_json(ref)
    rescue KrikriDocker::Errors::DockerAPIError
      nil
    end

    private def container_running?(raw : JSON::Any) : Bool
      state = raw["State"]?
      return false unless state
      (state["Running"]?.try(&.as_bool?) == true) && state["Ghost"]?.try(&.as_bool?) != true
    end

    private def container_paused?(raw : JSON::Any) : Bool
      raw["State"]?.try { |state_entry| state_entry["Paused"]? }.try(&.as_bool?) == true
    end

    private def container_removing?(raw : JSON::Any) : Bool
      raw["State"]?.try { |state_entry| state_entry["Status"]? }.try(&.as_s?) == "removing"
    end

    private def api_fail(api : KrikriDocker::API, ex : KrikriDocker::Errors::DockerAPIError) : Nil
      PluginHelpers::DockerSdkError.api_error_text(api.client, @params, ex)
    end

    private def raw_request(api : KrikriDocker::API, method : String, url : String, body : String? = nil, headers : HTTP::Headers? = nil) : KrikriDocker::Response
      api.client.request(method, url, headers, body)
    end

    private def raw_call(api : KrikriDocker::API, method : String, url : String, body : String? = nil, headers : HTTP::Headers? = nil) : KrikriDocker::Response
      resp = raw_request(api, method, url, body, headers)
      raise KrikriDocker::Errors::DockerAPIError.new(resp) unless resp.success?
      resp
    end

    private def esc(path : String) : String
      URI.encode_path_segment(path)
    end

    private def stop_container_op(api : KrikriDocker::API, container_id : String) : Nil
      if force_kill?
        kill_container_op(api, container_id)
        return
      end
      timeout = int_param("stop_timeout")
      @run.actions << JSON::Any.new({"stopped" => JSON::Any.new(container_id), "timeout" => timeout ? JSON::Any.new(timeout) : JSON::Any.new(nil)})
      @run.changed = true
      return if check_mode?
      url = "/containers/#{esc(container_id)}/stop"
      url += "?t=#{timeout}" if timeout
      begin
        raw_call(api, "POST", url)
      rescue ex : KrikriDocker::Errors::DockerAPIError
        raise ContainerOperationFailure.new("Error stopping container #{container_id}: #{PluginHelpers::DockerSdkError.api_error_text(api.client, @params, ex)}")
      end
    end

    private def kill_container_op(api : KrikriDocker::API, container_id : String) : Nil
      signal = str_param("kill_signal")
      action = {} of String => JSON::Any
      action["killed"] = JSON::Any.new(container_id)
      action["signal"] = signal ? JSON::Any.new(signal) : JSON::Any.new(nil)
      @run.actions << JSON::Any.new(action)
      @run.changed = true
      return if check_mode?
      url = "/containers/#{esc(container_id)}/kill"
      url += "?signal=#{URI.encode_path_segment(signal)}" if signal
      begin
        raw_call(api, "POST", url)
      rescue ex : KrikriDocker::Errors::DockerAPIError
        raise ContainerOperationFailure.new("Error killing container #{container_id}: #{PluginHelpers::DockerSdkError.api_error_text(api.client, @params, ex)}")
      end
    end

    private def remove_container_op(api : KrikriDocker::API, container_id : String) : Nil
      volume_state = !keep_volumes?
      action = {} of String => JSON::Any
      action["removed"] = JSON::Any.new(container_id)
      action["volume_state"] = JSON::Any.new(volume_state)
      action["link"] = JSON::Any.new(false)
      action["force"] = JSON::Any.new(false)
      @run.actions << JSON::Any.new(action)
      @run.changed = true
      return if check_mode?
      qs = "v=#{volume_state ? "True" : "False"}&link=False&force=False"
      begin
        raw_call(api, "DELETE", "/containers/#{esc(container_id)}?#{qs}")
      rescue ex : KrikriDocker::Errors::DockerAPIError
        raise ContainerOperationFailure.new("Error removing container #{container_id}: #{PluginHelpers::DockerSdkError.api_error_text(api.client, @params, ex)}")
      end
    end

    private def remove_container_force(api : KrikriDocker::API, container_id : String) : Nil
      # Real's recreate path removes with force semantics through its
      # remove call (force=False in the action; the daemon call in
      # the API driver carries force=True for the recreate remove).
      volume_state = !keep_volumes?
      action = {} of String => JSON::Any
      action["removed"] = JSON::Any.new(container_id)
      action["volume_state"] = JSON::Any.new(volume_state)
      action["link"] = JSON::Any.new(false)
      action["force"] = JSON::Any.new(false)
      @run.actions << JSON::Any.new(action)
      @run.changed = true
      return if check_mode?
      qs = "v=#{volume_state ? "True" : "False"}&link=False&force=True"
      begin
        raw_call(api, "DELETE", "/containers/#{esc(container_id)}?#{qs}")
      rescue ex : KrikriDocker::Errors::DockerAPIError
        raise ContainerOperationFailure.new("Error removing container #{container_id}: #{PluginHelpers::DockerSdkError.api_error_text(api.client, @params, ex)}")
      end
    end

    private def start_container_op(api : KrikriDocker::API, container_id : String) : JSON::Any?
      @run.actions << JSON::Any.new({"started" => JSON::Any.new(container_id)})
      @run.changed = true
      return inspect_container(api, container_id) if check_mode?
      begin
        raw_call(api, "POST", "/containers/#{esc(container_id)}/start")
      rescue ex : KrikriDocker::Errors::DockerAPIError
        raise ContainerOperationFailure.new("Error starting container #{container_id}: #{PluginHelpers::DockerSdkError.api_error_text(api.client, @params, ex)}")
      end
      detach_false_flow(api, container_id)
    end

    private def detach_false_flow(api : KrikriDocker::API, container_id : String) : JSON::Any? # ameba:disable Metrics/CyclomaticComplexity
      return inspect_container(api, container_id) unless has?("detach") && !true?(str_param("detach"))
      begin
        resp = raw_call(api, "POST", "/containers/#{esc(container_id)}/wait")
        status = JSON.parse(resp.body)["StatusCode"]?.try(&.as_i64?) || 0
      rescue ex : KrikriDocker::Errors::DockerAPIError
        raise ContainerOperationFailure.new("Error starting container #{container_id}: #{PluginHelpers::DockerSdkError.api_error_text(api.client, @params, ex)}")
      end
      @run.status = status.to_i32
      output : String
      if true?(str_param("auto_remove")) || (compat_mode? && true?(@params["auto_remove"]?))
        output = "Cannot retrieve result as auto_remove is enabled"
        if true?(@params["output_logs"]?)
          @run.warnings_list << "Cannot output_logs if auto_remove is enabled!"
        end
      else
        output = container_output(api, container_id)
        if true?(@params["output_logs"]?) && !output.empty?
          @run.warnings_list << output
        end
      end
      if true?(@params["cleanup"]?)
        remove_container_force(api, container_id)
      end
      insp = inspect_container(api, container_id)
      if insp
        h = insp.as_h.dup
        h["Output"] = JSON::Any.new(output)
        JSON::Any.new(h)
      else
        JSON::Any.new({"Output" => JSON::Any.new(output)})
      end
    end

    private def container_output(api : KrikriDocker::API, container_id : String) : String
      insp = inspect_container(api, container_id)
      return "" unless insp
      log_type = insp["HostConfig"]?.try { |host_entry| host_entry["LogConfig"]?.try { |log_entry| log_entry["Type"]? } }.try(&.as_s?)
      return "Result logged using `#{log_type}` driver" unless log_type.in?("json-file", "journald", "local")
      begin
        resp = raw_request(api, "GET", "/containers/#{esc(container_id)}/logs?stderr=1&stdout=1&timestamps=0&follow=0&tail=all")
        body = resp.body
        if (insp["Config"]?.try { |config_entry| config_entry["Tty"]?.try(&.as_bool?) } == true)
          body
        else
          demux_logs(body)
        end
      rescue
        ""
      end
    end

    private def demux_logs(body : String) : String
      bytes = body.to_slice
      result = IO::Memory.new
      idx = 0
      while idx + 8 <= bytes.size
        header = bytes[idx, 8]
        len = (header[4].to_i64 << 24) | (header[5].to_i64 << 16) | (header[6].to_i64 << 8) | header[7].to_i64
        break if len < 0 || idx + 8 + len > bytes.size
        result.write(bytes[(idx + 8)...(idx + 8 + len)])
        idx += 8 + len
      end
      if idx == 0
        body
      else
        result.to_s
      end
    end

    private def restart_container_op(api : KrikriDocker::API, container_id : String) : JSON::Any?
      timeout = int_param("stop_timeout")
      action = {} of String => JSON::Any
      action["restarted"] = JSON::Any.new(container_id)
      action["timeout"] = timeout ? JSON::Any.new(timeout) : JSON::Any.new(nil)
      @run.actions << JSON::Any.new(action)
      @run.changed = true
      return inspect_container(api, container_id) if check_mode?
      effective = timeout || 10
      begin
        raw_call(api, "POST", "/containers/#{esc(container_id)}/restart?t=#{effective}")
      rescue ex : KrikriDocker::Errors::DockerAPIError
        raise ContainerOperationFailure.new("Error restarting container #{container_id}: #{PluginHelpers::DockerSdkError.api_error_text(api.client, @params, ex)}")
      end
      inspect_container(api, container_id)
    end

    private def pause_container_op(api : KrikriDocker::API, container_id : String, pause : Bool) : Nil
      verb = pause ? "pausing" : "unpausing"
      endpoint = pause ? "pause" : "unpause"
      begin
        raw_call(api, "POST", "/containers/#{esc(container_id)}/#{endpoint}")
      rescue ex : KrikriDocker::Errors::DockerAPIError
        raise ModuleFailure.new("Error #{verb} container #{container_id}: #{PluginHelpers::DockerSdkError.api_error_text(api.client, @params, ex)}")
      end
    end

    private def create_op(api : KrikriDocker::API, image : String, name : String) : JSON::Any?
      params, networks_map = compose_create_parameters(api, image)
      action = {} of String => JSON::Any
      action["created"] = JSON::Any.new("Created container")
      action["create_parameters"] = JSON::Any.new(params)
      action["networks"] = JSON::Any.new(networks_map)
      @run.actions << JSON::Any.new(action)
      @run.changed = true
      return nil if check_mode?
      body = params.dup
      unless networks_map.empty?
        # string-keyed endpoints built by compose step
        endpoints = {} of String => JSON::Any
        networks_map.each do |net_name, config|
          endpoints[net_name] = endpoint_config(config.as_h)
        end
        body["NetworkingConfig"] = JSON::Any.new({"EndpointsConfig" => JSON::Any.new(endpoints)})
      end
      headers = HTTP::Headers{"Content-Type" => "application/json"}
      url = "/containers/create?name=#{URI.encode_path_segment(name)}"
      if (platform_value = params["platform"]?)
        url += "&platform=#{URI.encode_path_segment(platform_value.as_s)}"
        body.delete("platform")
      end
      begin
        resp = raw_call(api, "POST", url, body.to_json, headers)
        id = JSON.parse(resp.body)["Id"]?.try(&.as_s?)
        id ? inspect_container(api, id) : nil
      rescue ex : KrikriDocker::Errors::DockerAPIError
        raise ModuleFailure.new("Error creating container: #{PluginHelpers::DockerSdkError.api_error_text(api.client, @params, ex)}")
      end
    end

    private def endpoint_config(config : Hash(String, JSON::Any)) : JSON::Any
      result = {} of String => JSON::Any
      ipam = {} of String => JSON::Any
      config.each do |key, value|
        next if key == "name" || key == "id" || value.raw.nil?
        case key
        when "ipv4_address" then ipam["IPv4Address"] = value
        when "ipv6_address" then ipam["IPv6Address"] = value
        when "aliases"      then result["Aliases"] = value
        when "links"        then result["Links"] = normalize_links_value(value)
        when "mac_address"  then result["MacAddress"] = JSON::Any.new(value.as_s.tr("-", ":"))
        when "driver_opts"  then result["DriverOpts"] = Opts.stringify_dict(value)
        when "gw_priority"  then result["GwPriority"] = value
        else
          unknown = key
          raise ModuleFailure.new(%(Unknown parameter(s) for connect_container_to_network for Docker API driver: "#{unknown}"))
        end
      end
      result["IPAMConfig"] = JSON::Any.new(ipam) unless ipam.empty?
      JSON::Any.new(result)
    end

    private def normalize_links_value(value : JSON::Any) : JSON::Any
      arr = value.as_a?
      return value unless arr
      mapped = arr.map do |item|
        if item.raw.is_a?(Array)
          elems = item.as_a.map { |x| x.as_s? || x.raw.to_s }
          JSON::Any.new("#{elems[0]}:#{elems[1]? || elems[0]}")
        else
          s = item.as_s
          parts = s.split(':', 2)
          JSON::Any.new(parts.size == 1 ? "#{s}:#{s}" : s)
        end
      end
      JSON::Any.new(mapped)
    end

    private def compose_networks_for_create(api : KrikriDocker::API) : Hash(String, JSON::Any)
      result = {} of String => JSON::Any
      return result unless networks_cli_compatible?
      nets = requested_networks
      return result if nets.empty?
      version = api.client.api_version rescue "1.41"
      list = nets
      list = list.first(1) unless version_compare(version, "1.44") >= 0
      list.each do |net|
        h = net.raw.as_h.dup
        h.delete("id")
        result[net.name] = JSON::Any.new(h)
      end
      result
    end

    private def version_compare(a : String, b : String) : Int32
      a_parts = a.split('.').map { |part_entry| part_entry.to_i? || 0 }
      b_parts = b.split('.').map { |part_entry| part_entry.to_i? || 0 }
      [a_parts.size, b_parts.size].max.times do |i|
        diff = (a_parts[i]? || 0) <=> (b_parts[i]? || 0)
        return diff if diff != 0
      end
      0
    end

    private def compose_create_parameters(api : KrikriDocker::API, image : String) : {Hash(String, JSON::Any), Hash(String, JSON::Any)} # ameba:disable Metrics/CyclomaticComplexity
      params = {} of String => JSON::Any
      hc = {} of String => JSON::Any

      # detach/interactive group sets the stdio flags unconditionally.
      interactive = has?("interactive") ? true?(str_param("interactive")) : (default_value("interactive").try(&.as_bool?) || false)
      detach = has?("detach") ? true?(str_param("detach")) : (default_value("detach").try(&.as_bool?) == true)
      # Real always emits the four attach keys from this group.
      params["AttachStdout"] = JSON::Any.new(false)
      params["AttachStderr"] = JSON::Any.new(false)
      params["AttachStdin"] = JSON::Any.new(false)
      params["StdinOnce"] = JSON::Any.new(false)
      params["OpenStdin"] = interactive ? JSON::Any.new(true) : JSON::Any.new(nil)
      unless detach
        params["AttachStdout"] = JSON::Any.new(true)
        params["AttachStderr"] = JSON::Any.new(true)
        if interactive
          params["AttachStdin"] = JSON::Any.new(true)
          params["StdinOnce"] = JSON::Any.new(true)
        end
      end
      if has?("tty") || default_value("tty")
        params["Tty"] = JSON::Any.new(true?(str_param("tty")))
      end

      @expected_cache.each do |field, value|
        next unless value
        next if field.in?("detach", "interactive", "tty")
        apply_create_field(params, hc, field, value, api)
      end

      # Log group emits LogConfig whenever log_driver was given.
      if has?("log_driver")
        log_options = @expected_cache["log_options"]?
        hc["LogConfig"] = JSON::Any.new({
          "Type"   => JSON::Any.new(str_param("log_driver") || ""),
          "Config" => log_options ? JSON::Any.new((log_options.as_h).transform_values { |value_entry| JSON::Any.new(value_entry.as_s? || value_entry.raw.to_s) }) : JSON.parse("{}"),
        })
      end

      # Ports group: ExposedPorts always (possibly {}), PortBindings
      # and PublishAllPorts only when given (publish only when true).
      if (ports = ports_result(api))
        exposed_map = {} of String => JSON::Any
        ports.exposed.each { |port_entry| exposed_map[port_entry] = JSON.parse("{}") }
        params["ExposedPorts"] = JSON::Any.new(exposed_map)
        if has?("published_ports") || has?("ports")
          hc["PortBindings"] = JSON::Any.new(ports.bindings.transform_values { |entries| JSON::Any.new(entries) })
        end
        if has?("publish_all_ports") && true?(str_param("publish_all_ports"))
          hc["PublishAllPorts"] = JSON::Any.new(true)
        end
      else
        params["ExposedPorts"] = JSON.parse("{}")
      end

      # Mounts/volumes fragments.
      if (mr = mounts_result)
        hc["Mounts"] = JSON::Any.new(mr.mounts) unless mr.mounts.empty?
        params["Volumes"] = JSON::Any.new(mr.volumes) if has?("volumes") || mr.mounts.present?
        params["Volumes"] = JSON.parse("{}") if has?("volumes") && !params.has_key?("Volumes")
        hc["Binds"] = Opts.jstr(mr.binds) if has?("volumes") || !mr.binds.empty?
        if has?("volumes") && hc["Binds"]?.nil?
          hc["Binds"] = Opts.jstr(mr.binds)
        end
      elsif has?("volumes")
        params["Volumes"] = JSON.parse("{}")
      end

      if has?("platform")
        params["platform"] = JSON::Any.new(str_param("platform") || "")
      end

      params["HostConfig"] = JSON::Any.new(hc) unless hc.empty?
      params["Image"] = JSON::Any.new(image)
      networks_map = compose_networks_for_create(api)
      {params, networks_map}
    end

    private def apply_create_field(params : Hash(String, JSON::Any), hc : Hash(String, JSON::Any), field : String, value : JSON::Any, api : KrikriDocker::API) : Nil # ameba:disable Metrics/CyclomaticComplexity
      case field
      when "command"
        params["Cmd"] = value
      when "entrypoint"
        params["Entrypoint"] = value
      when "env"
        params["Env"] = value
      when "labels"
        params["Labels"] = value
      when "hostname"
        params["Hostname"] = value
      when "domainname"
        params["Domainname"] = value
      when "user"
        params["User"] = JSON::Any.new(daemon_user_string(value.as_s? || value.raw.to_s))
      when "working_dir"
        params["WorkingDir"] = value
      when "mac_address"
        params["MacAddress"] = JSON::Any.new(value.as_s.tr("-", ":"))
      when "healthcheck"
        params["Healthcheck"] = value
      when "stop_signal"
        params["StopSignal"] = value
      when "stop_timeout"
        params["StopTimeout"] = value
      when "restart_policy"
        retries = @expected_cache["restart_retries"]?
        hc["RestartPolicy"] = JSON::Any.new({
          "Name"              => JSON::Any.new(value.as_s? || value.raw.to_s),
          "MaximumRetryCount" => retries || JSON::Any.new(nil),
        })
      when "restart_retries"
        # folded into RestartPolicy above
      when "log_driver", "log_options"
        # handled in compose_create_parameters
      when "network_mode"
        hc["NetworkMode"] = value
      when "networks"
        # handled at create via NetworkingConfig
      when "exposed_ports", "published_ports", "publish_all_ports"
        # handled in the ports group
      when "mounts", "volumes"
        # handled in the mounts fragment
      when "platform"
        # handled above
      when "image"
        # set at the end
      when "cpus"
        hc["NanoCpus"] = value
      when "devices"
        hc["Devices"] = value
      when "device_read_bps"
        hc["BlkioDeviceReadBps"] = value
      when "device_write_bps"
        hc["BlkioDeviceWriteBps"] = value
      when "device_read_iops"
        hc["BlkioDeviceReadIOps"] = value
      when "device_write_iops"
        hc["BlkioDeviceWriteIOps"] = value
      when "device_requests"
        hc["DeviceRequests"] = value
      when "etc_hosts"
        hc["ExtraHosts"] = value
      when "links"
        hc["Links"] = value
      else
        config_key, host_key = create_keys(field)
        if config_key && host_key.nil?
          params[config_key] = value
        elsif host_key
          hc[host_key] = value
        end
      end
    end

    private def daemon_user_string(value : String) : String
      value
    end

    # field -> {Config key, HostConfig key}
    private def create_keys(field : String) : {String?, String?} # ameba:disable Metrics/CyclomaticComplexity
      case field
      when "tty"                 then {"Tty", nil}
      when "auto_remove"         then {nil, "AutoRemove"}
      when "blkio_weight"        then {nil, "BlkioWeight"}
      when "capabilities"        then {nil, "CapAdd"}
      when "cap_drop"            then {nil, "CapDrop"}
      when "cgroupns_mode"       then {nil, "CgroupnsMode"}
      when "cgroup_parent"       then {nil, "CgroupParent"}
      when "cpu_period"          then {nil, "CpuPeriod"}
      when "cpu_quota"           then {nil, "CpuQuota"}
      when "cpu_shares"          then {nil, "CpuShares"}
      when "cpuset_cpus"         then {nil, "CpusetCpus"}
      when "cpuset_mems"         then {nil, "CpusetMems"}
      when "device_cgroup_rules" then {nil, "DeviceCgroupRules"}
      when "dns_servers"         then {nil, "Dns"}
      when "dns_opts"            then {nil, "DnsOptions"}
      when "dns_search_domains"  then {nil, "DnsSearch"}
      when "groups"              then {nil, "GroupAdd"}
      when "init"                then {nil, "Init"}
      when "ipc_mode"            then {nil, "IpcMode"}
      when "kernel_memory"       then {nil, "KernelMemory"}
      when "memory"              then {nil, "Memory"}
      when "memory_reservation"  then {nil, "MemoryReservation"}
      when "memory_swap"         then {nil, "MemorySwap"}
      when "memory_swappiness"   then {nil, "MemorySwappiness"}
      when "oom_killer"          then {nil, "OomKillDisable"}
      when "oom_score_adj"       then {nil, "OomScoreAdj"}
      when "pid_mode"            then {nil, "PidMode"}
      when "pids_limit"          then {nil, "PidsLimit"}
      when "privileged"          then {nil, "Privileged"}
      when "read_only"           then {nil, "ReadonlyRootfs"}
      when "runtime"             then {nil, "Runtime"}
      when "security_opts"       then {nil, "SecurityOpt"}
      when "shm_size"            then {nil, "ShmSize"}
      when "storage_opts"        then {nil, "StorageOpt"}
      when "sysctls"             then {nil, "Sysctls"}
      when "tmpfs"               then {nil, "Tmpfs"}
      when "ulimits"             then {nil, "Ulimits"}
      when "userns_mode"         then {nil, "UsernsMode"}
      when "uts"                 then {nil, "UTSMode"}
      when "volume_driver"       then {nil, "VolumeDriver"}
      when "volumes_from"        then {nil, "VolumesFrom"}
      else                            {nil, nil}
      end
    end

    private def update_parameters : Hash(String, JSON::Any) # ameba:disable Metrics/CyclomaticComplexity
      result = {} of String => JSON::Any
      Opts::FIELDS.each do |field, spec|
        next unless spec.updatable
        next unless given_or_compat?(field)
        value = @expected_cache[field]?
        next unless value
        case field
        when "restart_policy"
          retries = @expected_cache["restart_retries"]?
          result["RestartPolicy"] = JSON::Any.new({
            "Name"              => JSON::Any.new(value.as_s? || value.raw.to_s),
            "MaximumRetryCount" => retries || JSON::Any.new(nil),
          })
        when "restart_retries"
          next if has?("restart_policy")
          # restart_retries alone cannot update (real's update group
          # needs restart_policy in values); skip.
        when "blkio_weight"       then result["BlkioWeight"] = value
        when "cpu_period"         then result["CpuPeriod"] = value
        when "cpu_quota"          then result["CpuQuota"] = value
        when "cpu_shares"         then result["CpuShares"] = value
        when "cpuset_cpus"        then result["CpusetCpus"] = value
        when "cpuset_mems"        then result["CpusetMems"] = value
        when "kernel_memory"      then result["KernelMemory"] = value
        when "memory"             then result["Memory"] = value
        when "memory_reservation" then result["MemoryReservation"] = value
        when "memory_swap"        then result["MemorySwap"] = value
        end
      end
      result
    end

    private def update_limits_op(api : KrikriDocker::API, container_raw : JSON::Any) : JSON::Any?
      _non, updatable = collect_differences(api, container_raw)
      return container_raw if updatable.empty?
      updatable.each { |driver_entry| @run.add_diff(driver_entry.name, sort_diff_value(driver_entry.parameter, driver_entry.name), sort_diff_value(driver_entry.active, driver_entry.name)) }
      params = update_parameters
      return container_raw if params.empty?
      container_id = container_raw["Id"]?.try(&.as_s?) || ""
      action = {} of String => JSON::Any
      action["updated"] = JSON::Any.new(container_id)
      action["update_parameters"] = JSON::Any.new(params)
      @run.actions << JSON::Any.new(action)
      @run.changed = true
      return inspect_container(api, container_id) if check_mode?
      headers = HTTP::Headers{"Content-Type" => "application/json"}
      begin
        raw_call(api, "POST", "/containers/#{esc(container_id)}/update", params.to_json, headers)
      rescue ex : KrikriDocker::Errors::DockerAPIError
        raise ModuleFailure.new("Error updating container #{container_id}: #{PluginHelpers::DockerSdkError.api_error_text(api.client, @params, ex)}")
      end
      inspect_container(api, container_id) || container_raw
    end

    # ---- present/absent flows ----

    private def run_present(api : KrikriDocker::API, name : String, state : String, expected : Hash(String, JSON::Any), healthy_max_wait : Float64?, check_mode : Bool) : Nil # ameba:disable Metrics/CyclomaticComplexity
      unless state.in?("started", "present", "healthy", "stopped")
        raise ModuleFailure.new("value of state must be one of: absent, present, healthy, started, stopped, got: #{state}")
      end
      if state == "present" && !has?("image")
        # Real's required_if fires before any daemon contact; the
        # plugin-level wording matches AnsibleModule's.
        raise ModuleFailure.new("missing required arguments: image")
      end

      existing_summary = find_container(api, name)
      existing_raw = existing_summary ? inspect_container(api, existing_summary.id) : nil
      was_running = existing_raw ? container_running?(existing_raw) : false
      was_paused = existing_raw ? container_paused?(existing_raw) : false
      container_raw : JSON::Any? = existing_raw
      container_created = false

      if existing_raw.nil? || container_removing?(existing_raw)
        unless has?("image")
          raise ModuleFailure.new("Cannot create container when image is not specified!")
        end
        @run.add_diff("exists", JSON::Any.new(true), JSON::Any.new(false))
        if existing_raw && container_removing?(existing_raw) && !check_mode
          wait_for_removal(api, existing_raw["Id"].as_s)
          existing_raw = nil
        end
        param_image_json(api)
        pull_image_step(api)
        created = create_op(api, str_param("image") || "", name)
        container_raw = created || existing_raw
        container_created = true
      else
        raw = existing_raw.not_nil! # ameba:disable Lint/NotNil
        @current_api = api
        @current_container_raw = raw
        non_updatable, _updatable = collect_differences(api, raw)
        image_diff = false
        if comparison_mode("image", "strict") == "strict"
          param_img = param_image_json(api)
          if param_img && (pid = param_img["Id"]?.try(&.as_s?)) && (cid = raw["Image"]?.try(&.as_s?)) && pid != cid
            image_diff = true
            @run.add_diff("image", JSON::Any.new(pid), JSON::Any.new(cid))
          end
          if (@params["image_name_mismatch"]? || "recreate") == "recreate" && has?("image")
            container_image_name = raw["Config"]?.try { |config_entry| config_entry["Image"]? }.try(&.as_s?)
            if container_image_name && str_param("image") != container_image_name
              non_updatable << Difference.new("image_name", JSON::Any.new(str_param("image") || ""), JSON::Any.new(container_image_name))
            end
          end
        end
        recreate = image_diff || !non_updatable.empty? || true?(str_param("recreate"))
        if recreate
          non_updatable.each { |driver_entry| @run.add_diff(driver_entry.name, sort_diff_value(driver_entry.parameter, driver_entry.name), sort_diff_value(driver_entry.active, driver_entry.name)) }
          @run.image_different = image_diff
          legacy_diffs_json(non_updatable).each { |entry| @run.diff_differences << entry }
          image_to_use = str_param("image") || raw["Image"]?.try(&.as_s?)
          unless image_to_use
            raise ModuleFailure.new("Cannot recreate container when image is not specified or cannot be extracted from current container!")
          end
          container_id = raw["Id"].as_s
          if container_running?(raw)
            stop_container_op(api, container_id)
          end
          remove_container_force(api, container_id)
          unless check_mode
            wait_for_removal(api, container_id)
          end
          pull_image_step(api)
          created = create_op(api, image_to_use, name)
          container_raw = created || existing_raw
          container_created = true
        end
      end

      if container_raw
        current = container_raw.not_nil! # ameba:disable Lint/NotNil
        if !container_created
          updated = update_limits_op(api, current)
          current = updated || current
        end
        if has?("restart_retries") && !has?("restart_policy")
          # nothing: real's update needs restart_policy present
        end
        current = update_networks_op(api, current, container_created) || current

        if state.in?("started", "healthy") && !container_running?(current)
          @run.add_diff("running", JSON::Any.new(true), JSON::Any.new(was_running))
          started = start_existing_or_created(api, current, check_mode)
          current = started || current
        elsif state.in?("started", "healthy") && true?(str_param("restart"))
          @run.add_diff("running", JSON::Any.new(true), JSON::Any.new(was_running))
          @run.add_diff("restarted", JSON::Any.new(true), JSON::Any.new(false))
          restarted = restart_container_op(api, current["Id"].as_s)
          current = restarted || current
        elsif state == "stopped" && container_running?(current)
          @run.add_diff("running", JSON::Any.new(false), JSON::Any.new(was_running))
          stop_container_op(api, current["Id"].as_s)
          current = inspect_container(api, current["Id"].as_s) || current
        end

        if state.in?("started", "healthy") && has?("paused")
          desired = true?(str_param("paused"))
          if container_paused?(current) != desired
            @run.add_diff("paused", JSON::Any.new(desired), JSON::Any.new(was_paused))
            unless check_mode
              pause_container_op(api, current["Id"].as_s, desired)
              current = inspect_container(api, current["Id"].as_s) || current
            end
            @run.changed = true
            @run.actions << JSON::Any.new({"set_paused" => JSON::Any.new(desired)})
          end
        end
        @run.facts = current
      end

      if state == "healthy" && !check_mode && @run.facts
        wait_result = wait_for_healthy(api, @run.facts.not_nil!) # ameba:disable Lint/NotNil
        @run.facts = wait_result if wait_result
      end
    end

    private def start_existing_or_created(api : KrikriDocker::API, current : JSON::Any, check_mode : Bool) : JSON::Any?
      container_id = current["Id"]?.try(&.as_s?) || ""
      result = start_container_op(api, container_id)
      result
    end

    private def wait_for_removal(api : KrikriDocker::API, container_id : String) : Nil
      timeout_raw = @params["removal_wait_timeout"]?
      max_wait = timeout_raw.try(&.to_f64?)
      delay = 1.0
      total = 0.0
      loop do
        raw = inspect_container(api, container_id)
        return if raw.nil?
        status = raw["State"]?.try { |state_entry| state_entry["Status"]? }.try(&.as_s?)
        return unless status == "removing"
        if max_wait
          if total > max_wait || delay < 1e-4
            raise ModuleFailure.new(%(Timeout of #{max_wait} seconds exceeded while waiting for container "#{container_id}"))
          end
          delay = [delay, max_wait - total].min if total + delay > max_wait
        end
        ::sleep(delay.seconds)
        total += delay
        delay = [delay * 1.1, 10.0].min
      end
    end

    private def wait_for_healthy(api : KrikriDocker::API, facts : JSON::Any) : JSON::Any?
      container_id = facts["Id"]?.try(&.as_s?) || ""
      max_wait = parse_healthy_wait_timeout.as(Float64?)
      inspect_fn = PluginHelpers::DockerHealthWait::InspectFn.new do
        api.containers.inspect_json(container_id)
      rescue ex : KrikriDocker::Errors::DockerAPIError
        next nil if ex.status_code == 404
        raise PluginHelpers::DockerHealthWait::Failure.new("Error inspecting container: #{ex.message}")
      end
      sleep_fn = PluginHelpers::DockerHealthWait::SleepFn.new { |delay| ::sleep(delay.seconds) }
      begin
        result = PluginHelpers::DockerHealthWait.wait_for_healthy(container_id, max_wait, inspect_fn, sleep_fn)
        result
      rescue ex : PluginHelpers::DockerHealthWait::Failure
        @run.facts = ex.container_json if ex.container_json
        msg_result = PluginResult.new(changed: false, failed: true, msg: ex.message || "")
        msg_result.extra["container"] = ex.container_json.not_nil! if ex.container_json # ameba:disable Lint/NotNil
        @healthy_failure = msg_result
        raise ModuleFailure.new(ex.message || "")
      end
    end

    @healthy_failure : PluginResult? = nil

    private def update_networks_op(api : KrikriDocker::API, container_raw : JSON::Any, container_created : Bool) : JSON::Any? # ameba:disable Metrics/CyclomaticComplexity
      nets_mode = comparison_mode("networks", "allow_more_present")
      return container_raw if nets_mode == "ignore" && !container_created
      nets = requested_networks
      container_id = container_raw["Id"]?.try(&.as_s?) || ""
      connected_networks = container_raw["NetworkSettings"]?.try { |settings_entry| settings_entry["Networks"]? }.try(&.as_h?) || {} of String => JSON::Any

      # Differences for requested networks with wrong settings.
      diffs = [] of JSON::Any
      diff_params = [] of RequestedNetwork
      nets.each do |net|
        info = connected_networks[net.name]?
        if info.nil?
          diffs << JSON::Any.new({"parameter" => net.raw, "container" => JSON::Any.new(nil)})
          diff_params << net
        else
          ipam = info["IPAMConfig"]?.try(&.as_h?) || {} of String => JSON::Any
          differs = false
          if (v4 = net.ipv4) && normalize_ip(v4) != normalize_ip(ipam["IPv4Address"]?.try(&.as_s?))
            differs = true
          end
          if (v6 = net.ipv6) && normalize_ip(v6) != normalize_ip(ipam["IPv6Address"]?.try(&.as_s?))
            differs = true
          end
          if (aliases = net.aliases) && !aliases.empty?
            actual_aliases = info["Aliases"]?.try { |a| a.as_a?.try(&.map { |x| x.as_s? || x.raw.to_s }) }
            unless actual_aliases && aliases.all? { |a| actual_aliases.includes?(a) }
              differs = true
            end
          end
          if (links = net.links_raw) && !links.empty?
            expected_links = links.map do |link|
              parts = link.split(':', 2)
              parts.size == 1 ? "#{link}:#{link}" : link
            end
            actual_links = info["Links"]?.try { |a| a.as_a?.try(&.map { |x| x.as_s? || x.raw.to_s }) }
            unless actual_links && expected_links.all? { |link_entry| actual_links.includes?(link_entry) }
              differs = true
            end
          end
          if (mac = net.mac_address) && mac != info["MacAddress"]?.try(&.as_s?)
            differs = true
          end
          if differs
            container_view = {} of String => JSON::Any
            container_view["name"] = JSON::Any.new(net.name)
            container_view["ipv4_address"] = ipam["IPv4Address"]? || JSON::Any.new(nil)
            container_view["ipv6_address"] = ipam["IPv6Address"]? || JSON::Any.new(nil)
            container_view["aliases"] = info["Aliases"]? || JSON::Any.new(nil)
            container_view["links"] = info["Links"]? || JSON::Any.new(nil)
            container_view["mac_address"] = info["MacAddress"]? || JSON::Any.new(nil)
            diffs << JSON::Any.new({"parameter" => net.raw, "container" => JSON::Any.new(container_view)})
            diff_params << net
          end
        end
      end

      unless diffs.empty?
        diffs.each { |entry| @run.diff_differences << JSON::Any.new({"network_differences" => entry}) }
        diff_params.each_with_index do |net, idx|
          info = diffs[idx]["container"]?
          @run.add_diff("network.#{net.name}", net.raw, info || JSON::Any.new(nil))
        end
        @run.changed = true
        diffs.each_with_index do |diff, idx|
          net = diff_params[idx]
          if diff["container"]? && !diff["container"].raw.nil?
            @run.actions << JSON::Any.new({"removed_from_network" => JSON::Any.new(net.name)})
            unless check_mode?
              begin
                raw_call(api, "POST", "/networks/#{esc(net.name)}/disconnect", {"Container" => container_id}.to_json, HTTP::Headers{"Content-Type" => "application/json"})
              rescue ex : KrikriDocker::Errors::DockerAPIError
                raise ModuleFailure.new("Error disconnecting container from network #{net.name} - #{PluginHelpers::DockerSdkError.api_error_text(api.client, @params, ex)}")
              end
            end
          end
          connect_action = {} of String => JSON::Any
          connect_action["added_to_network"] = JSON::Any.new(net.name)
          connect_action["network_parameters"] = net.raw
          @run.actions << JSON::Any.new(connect_action)
          unless check_mode?
            begin
              endpoint = endpoint_config(net.raw.as_h)
              body = {"Container" => container_id, "EndpointConfig" => endpoint.as_h}.to_json
              raw_call(api, "POST", "/networks/#{esc(net.name)}/connect", body, HTTP::Headers{"Content-Type" => "application/json"})
            rescue ex : KrikriDocker::Errors::DockerAPIError
              raise ModuleFailure.new("Error connecting container to network #{net.name} - #{PluginHelpers::DockerSdkError.api_error_text(api.client, @params, ex)}")
            end
          end
        end
      end

      if nets_mode == "strict" && has?("networks")
        requested_names = nets.map(&.name)
        extras = connected_networks.keys.reject { |net_entry| requested_names.includes?(net_entry) }
        unless extras.empty?
          purge_list = extras.map do |net_entry|
            JSON::Any.new({"name" => JSON::Any.new(net_entry), "id" => JSON::Any.new(connected_networks[net_entry]["NetworkID"]?.try(&.as_s?) || "")})
          end
          @run.diff_differences << JSON::Any.new({"purge_networks" => JSON::Any.new(purge_list)})
          extras.each do |net_entry|
            extra = {"name" => JSON::Any.new(net_entry), "id" => JSON::Any.new(connected_networks[net_entry]["NetworkID"]?.try(&.as_s?) || "")}
            @run.add_diff("network.#{net_entry}", JSON::Any.new(nil), JSON::Any.new(extra))
            @run.actions << JSON::Any.new({"removed_from_network" => JSON::Any.new(net_entry)})
            unless check_mode?
              begin
                raw_call(api, "POST", "/networks/#{esc(net_entry)}/disconnect", {"Container" => container_id}.to_json, HTTP::Headers{"Content-Type" => "application/json"})
              rescue ex : KrikriDocker::Errors::DockerAPIError
                raise ModuleFailure.new("Error disconnecting container from network #{net_entry} - #{PluginHelpers::DockerSdkError.api_error_text(api.client, @params, ex)}")
              end
            end
          end
          @run.changed = true
        end
      end

      inspect_container(api, container_id) || container_raw
    end

    private def normalize_ip(value : String?) : String?
      return nil unless value
      parts = value.split('/')
      return parts[0] if parts.size == 2 && parts[1].matches?(/\A\d+\z/)
      value
    end

    private def run_absent(api : KrikriDocker::API, name : String, check_mode : Bool) : Nil
      summary = find_container(api, name)
      return unless summary
      raw = inspect_container(api, summary.id)
      return unless raw
      container_id = raw["Id"]?.try(&.as_s?) || summary.id
      if container_running?(raw)
        @run.add_diff("running", JSON::Any.new(false), JSON::Any.new(true))
        stop_container_op(api, container_id)
      end
      @run.add_diff("exists", JSON::Any.new(false), JSON::Any.new(true))
      remove_container_op(api, container_id)
      @run.facts = nil
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::DockerContainerPlugin.new(config)
plugin.run
