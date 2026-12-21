#!/usr/bin/env crystal
# containers.podman.podman_container - full port of containers.podman
# 1.17.0's podman_container.py + module_utils/podman/podman_container_lib.py.
#
# Modelled surfaces: the AnsibleModule argument spec (all 143 options,
# aliases, defaults, type conversion, suboption dict pass, choices and
# unsupported-parameter wording), main()'s present/created-without-image
# check, PodmanManager's image existence/pull and get_bin_path probe, the
# state machine for absent/present/started/stopped/created/quadlet, the
# PodmanModuleParams argv builder, the PodmanContainerDiff idempotency
# comparison (and --diff payload), start/stop/delete flags, the
# generate_systemd/delete_systemd file handling and the ContainerQuadlet
# writer. Process output is reported back in the module's own keys
# (actions, container, podman_actions, stdout, stderr, podman_systemd,
# podman_quadlet, diff, podman_version); the podman executable is driven
# through the same argv the Python module builds, so a fake podman stub
# yields deterministic byte-for-byte comparisons in the divergence corpus.
require "json"
require "big"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/podman_container"
require "../src/krikri/py_json"

module Krikri
  class PodmanContainerPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    SPEC = {
      "name"                       => %w[],
      "executable"                 => %w[],
      "state"                      => %w[],
      "image"                      => %w[],
      "annotation"                 => %w[],
      "arch"                       => %w[],
      "attach"                     => %w[],
      "authfile"                   => %w[],
      "blkio_weight"               => %w[],
      "blkio_weight_device"        => %w[],
      "cap_add"                    => %w[capabilities],
      "cap_drop"                   => %w[],
      "cgroup_conf"                => %w[],
      "cgroup_parent"              => %w[],
      "cgroupns"                   => %w[],
      "cgroups"                    => %w[],
      "chrootdirs"                 => %w[],
      "cidfile"                    => %w[],
      "cmd_args"                   => %w[],
      "conmon_pidfile"             => %w[],
      "command"                    => %w[],
      "cpu_period"                 => %w[],
      "cpu_quota"                  => %w[],
      "cpu_rt_period"              => %w[],
      "cpu_rt_runtime"             => %w[],
      "cpu_shares"                 => %w[],
      "cpus"                       => %w[],
      "cpuset_cpus"                => %w[],
      "cpuset_mems"                => %w[],
      "decryption_key"             => %w[],
      "delete_depend"              => %w[],
      "delete_time"                => %w[],
      "delete_volumes"             => %w[],
      "detach"                     => %w[],
      "debug"                      => %w[],
      "detach_keys"                => %w[],
      "device"                     => %w[],
      "device_cgroup_rule"         => %w[],
      "device_read_bps"            => %w[],
      "device_read_iops"           => %w[],
      "device_write_bps"           => %w[],
      "device_write_iops"          => %w[],
      "dns"                        => %w[dns_servers],
      "dns_option"                 => %w[dns_opts],
      "dns_search"                 => %w[dns_search_domains],
      "entrypoint"                 => %w[],
      "env"                        => %w[],
      "env_file"                   => %w[env_files],
      "env_host"                   => %w[],
      "env_merge"                  => %w[],
      "etc_hosts"                  => %w[add_hosts],
      "expose"                     => %w[exposed exposed_ports],
      "force_restart"              => %w[restart],
      "force_delete"               => %w[],
      "generate_systemd"           => %w[],
      "gidmap"                     => %w[],
      "gpus"                       => %w[],
      "group_add"                  => %w[groups],
      "group_entry"                => %w[],
      "healthcheck"                => %w[health_cmd],
      "healthcheck_interval"       => %w[health_interval],
      "healthcheck_retries"        => %w[health_retries],
      "healthcheck_start_period"   => %w[health_start_period],
      "health_startup_cmd"         => %w[],
      "health_startup_interval"    => %w[],
      "health_startup_retries"     => %w[],
      "health_startup_success"     => %w[],
      "health_startup_timeout"     => %w[],
      "healthcheck_timeout"        => %w[health_timeout],
      "healthcheck_failure_action" => %w[health_on_failure],
      "hooks_dir"                  => %w[],
      "hostname"                   => %w[],
      "hostuser"                   => %w[],
      "http_proxy"                 => %w[],
      "image_volume"               => %w[],
      "image_strict"               => %w[],
      "init"                       => %w[],
      "init_ctr"                   => %w[],
      "init_path"                  => %w[],
      "interactive"                => %w[],
      "ip"                         => %w[],
      "ip6"                        => %w[],
      "ipc"                        => %w[ipc_mode],
      "kernel_memory"              => %w[],
      "label"                      => %w[labels],
      "label_file"                 => %w[],
      "log_driver"                 => %w[],
      "log_level"                  => %w[],
      "log_opt"                    => %w[log_options],
      "mac_address"                => %w[],
      "memory"                     => %w[],
      "memory_reservation"         => %w[],
      "memory_swap"                => %w[],
      "memory_swappiness"          => %w[],
      "mount"                      => %w[mounts],
      "network"                    => %w[net network_mode],
      "network_aliases"            => %w[network_alias],
      "no_healthcheck"             => %w[],
      "no_hosts"                   => %w[],
      "oom_kill_disable"           => %w[],
      "oom_score_adj"              => %w[],
      "os"                         => %w[],
      "passwd"                     => %w[],
      "passwd_entry"               => %w[],
      "personality"                => %w[],
      "pid"                        => %w[pid_mode],
      "pid_file"                   => %w[],
      "pids_limit"                 => %w[],
      "platform"                   => %w[],
      "pod"                        => %w[],
      "pod_id_file"                => %w[],
      "preserve_fd"                => %w[],
      "preserve_fds"               => %w[],
      "privileged"                 => %w[],
      "publish"                    => %w[ports published published_ports],
      "publish_all"                => %w[],
      "pull"                       => %w[],
      "quadlet_dir"                => %w[],
      "quadlet_filename"           => %w[],
      "quadlet_file_mode"          => %w[],
      "quadlet_options"            => %w[],
      "rdt_class"                  => %w[],
      "read_only"                  => %w[],
      "read_only_tmpfs"            => %w[],
      "recreate"                   => %w[],
      "requires"                   => %w[],
      "restart_policy"             => %w[],
      "restart_time"               => %w[],
      "retry"                      => %w[],
      "retry_delay"                => %w[],
      "rm"                         => %w[remove auto_remove],
      "rmi"                        => %w[],
      "rootfs"                     => %w[],
      "seccomp_policy"             => %w[],
      "secrets"                    => %w[],
      "sdnotify"                   => %w[],
      "security_opt"               => %w[],
      "shm_size"                   => %w[],
      "shm_size_systemd"           => %w[],
      "sig_proxy"                  => %w[],
      "stop_signal"                => %w[],
      "stop_timeout"               => %w[],
      "stop_time"                  => %w[],
      "subgidname"                 => %w[],
      "subuidname"                 => %w[],
      "sysctl"                     => %w[],
      "systemd"                    => %w[],
      "timeout"                    => %w[],
      "timezone"                   => %w[],
      "tls_verify"                 => %w[],
      "tmpfs"                      => %w[],
      "tty"                        => %w[],
      "uidmap"                     => %w[],
      "ulimit"                     => %w[ulimits],
      "umask"                      => %w[],
      "unsetenv"                   => %w[],
      "unsetenv_all"               => %w[],
      "user"                       => %w[],
      "userns"                     => %w[userns_mode],
      "uts"                        => %w[],
      "variant"                    => %w[],
      "volume"                     => %w[volumes],
      "volumes_from"               => %w[],
      "workdir"                    => %w[working_dir],
    }
    # Ansible's argument_spec types (containers.podman 1.17.0
    # ARGUMENTS_SPEC_CONTAINER) in declaration order; SPEC above already
    # carries the declaration order and aliases.
    PARAM_TYPES = {
      "name"                       => "str",
      "executable"                 => "str",
      "state"                      => "str",
      "image"                      => "str",
      "annotation"                 => "dict",
      "arch"                       => "str",
      "attach"                     => "list",
      "authfile"                   => "path",
      "blkio_weight"               => "int",
      "blkio_weight_device"        => "dict",
      "cap_add"                    => "list",
      "cap_drop"                   => "list",
      "cgroup_conf"                => "dict",
      "cgroup_parent"              => "path",
      "cgroupns"                   => "str",
      "cgroups"                    => "str",
      "chrootdirs"                 => "str",
      "cidfile"                    => "path",
      "cmd_args"                   => "list",
      "conmon_pidfile"             => "path",
      "command"                    => "raw",
      "cpu_period"                 => "int",
      "cpu_quota"                  => "int",
      "cpu_rt_period"              => "int",
      "cpu_rt_runtime"             => "int",
      "cpu_shares"                 => "int",
      "cpus"                       => "str",
      "cpuset_cpus"                => "str",
      "cpuset_mems"                => "str",
      "decryption_key"             => "str",
      "delete_depend"              => "bool",
      "delete_time"                => "str",
      "delete_volumes"             => "bool",
      "detach"                     => "bool",
      "debug"                      => "bool",
      "detach_keys"                => "str",
      "device"                     => "list",
      "device_cgroup_rule"         => "str",
      "device_read_bps"            => "list",
      "device_read_iops"           => "list",
      "device_write_bps"           => "list",
      "device_write_iops"          => "list",
      "dns"                        => "list",
      "dns_option"                 => "str",
      "dns_search"                 => "list",
      "entrypoint"                 => "str",
      "env"                        => "dict",
      "env_file"                   => "list",
      "env_host"                   => "bool",
      "env_merge"                  => "dict",
      "etc_hosts"                  => "dict",
      "expose"                     => "list",
      "force_restart"              => "bool",
      "force_delete"               => "bool",
      "generate_systemd"           => "dict",
      "gidmap"                     => "list",
      "gpus"                       => "str",
      "group_add"                  => "list",
      "group_entry"                => "str",
      "healthcheck"                => "str",
      "healthcheck_interval"       => "str",
      "healthcheck_retries"        => "int",
      "healthcheck_start_period"   => "str",
      "health_startup_cmd"         => "str",
      "health_startup_interval"    => "str",
      "health_startup_retries"     => "int",
      "health_startup_success"     => "int",
      "health_startup_timeout"     => "str",
      "healthcheck_timeout"        => "str",
      "healthcheck_failure_action" => "str",
      "hooks_dir"                  => "list",
      "hostname"                   => "str",
      "hostuser"                   => "str",
      "http_proxy"                 => "bool",
      "image_volume"               => "str",
      "image_strict"               => "bool",
      "init"                       => "bool",
      "init_ctr"                   => "str",
      "init_path"                  => "str",
      "interactive"                => "bool",
      "ip"                         => "str",
      "ip6"                        => "str",
      "ipc"                        => "str",
      "kernel_memory"              => "str",
      "label"                      => "dict",
      "label_file"                 => "str",
      "log_driver"                 => "str",
      "log_level"                  => "str",
      "log_opt"                    => "dict",
      "mac_address"                => "str",
      "memory"                     => "str",
      "memory_reservation"         => "str",
      "memory_swap"                => "str",
      "memory_swappiness"          => "int",
      "mount"                      => "list",
      "network"                    => "list",
      "network_aliases"            => "list",
      "no_healthcheck"             => "bool",
      "no_hosts"                   => "bool",
      "oom_kill_disable"           => "bool",
      "oom_score_adj"              => "int",
      "os"                         => "str",
      "passwd"                     => "bool",
      "passwd_entry"               => "str",
      "personality"                => "str",
      "pid"                        => "str",
      "pid_file"                   => "path",
      "pids_limit"                 => "str",
      "platform"                   => "str",
      "pod"                        => "str",
      "pod_id_file"                => "path",
      "preserve_fd"                => "list",
      "preserve_fds"               => "str",
      "privileged"                 => "bool",
      "publish"                    => "list",
      "publish_all"                => "bool",
      "pull"                       => "str",
      "quadlet_dir"                => "path",
      "quadlet_filename"           => "str",
      "quadlet_file_mode"          => "raw",
      "quadlet_options"            => "list",
      "rdt_class"                  => "str",
      "read_only"                  => "bool",
      "read_only_tmpfs"            => "bool",
      "recreate"                   => "bool",
      "requires"                   => "list",
      "restart_policy"             => "str",
      "restart_time"               => "str",
      "retry"                      => "int",
      "retry_delay"                => "str",
      "rm"                         => "bool",
      "rmi"                        => "bool",
      "rootfs"                     => "bool",
      "seccomp_policy"             => "str",
      "secrets"                    => "list",
      "sdnotify"                   => "str",
      "security_opt"               => "list",
      "shm_size"                   => "str",
      "shm_size_systemd"           => "str",
      "sig_proxy"                  => "bool",
      "stop_signal"                => "int",
      "stop_timeout"               => "int",
      "stop_time"                  => "str",
      "subgidname"                 => "str",
      "subuidname"                 => "str",
      "sysctl"                     => "dict",
      "systemd"                    => "str",
      "timeout"                    => "int",
      "timezone"                   => "str",
      "tls_verify"                 => "bool",
      "tmpfs"                      => "dict",
      "tty"                        => "bool",
      "uidmap"                     => "list",
      "ulimit"                     => "list",
      "umask"                      => "str",
      "unsetenv"                   => "list",
      "unsetenv_all"               => "bool",
      "user"                       => "str",
      "userns"                     => "str",
      "uts"                        => "str",
      "variant"                    => "str",
      "volume"                     => "list",
      "volumes_from"               => "list",
      "workdir"                    => "str",
    }

    CHOICES = {
      "state"                      => %w[absent present stopped started created quadlet],
      "attach"                     => %w[stdout stderr stdin],
      "healthcheck_failure_action" => %w[none kill restart stop],
      "image_volume"               => %w[bind tmpfs ignore],
      "init_ctr"                   => %w[once always],
      "log_driver"                 => %w[k8s-file journald json-file],
      "log_level"                  => %w[debug info warn error fatal panic],
      "pull"                       => %w[always missing never newer],
    }

    DEFAULTS = {
      "executable"       => JSON::Any.new("podman"),
      "state"            => JSON::Any.new("started"),
      "detach"           => JSON::Any.new(true),
      "debug"            => JSON::Any.new(false),
      "force_restart"    => JSON::Any.new(false),
      "force_delete"     => JSON::Any.new(true),
      "generate_systemd" => JSON::Any.new({} of String => JSON::Any),
      "image_strict"     => JSON::Any.new(false),
      "recreate"         => JSON::Any.new(false),
    }

    LOG_OPT_SUBOPTIONS = %w[max_size path tag]

    # The module's own result-data insertion order (results dict in
    # PodmanManager): actions, container, podman_actions, then the
    # stdout/stderr podman_version/podman_systemd/podman_quadlet that
    # update_container_result adds. changed/failed/deprecations/exception/
    # msg/diff are dataclass lead fields in 2.21's registered result.
    KEY_ORDER = %w[changed actions container podman_actions stdout stderr diff podman_version podman_systemd podman_quadlet]

    INTERNAL_PARAM_KEYS = %w[
      _module_name _verbosity _environment
      __raw_pty_merge __raw_pty_term __script_pty_term __krikri_remote_tty
    ]

    class ModuleFailure < Exception
      getter result : PluginResult

      def initialize(@result : PluginResult)
        super(@result.msg)
      end
    end

    class BuilderFailure < Exception
    end

    class ConvError < Exception
    end

    alias PC = PluginHelpers::PodmanContainer

    @values = {} of String => JSON::Any
    @param_order = [] of String
    @secret_values = [] of String
    @check_mode = false
    @diff_mode = false
    @actions = [] of String
    @container_actions = [] of String
    @stdout = ""
    @stderr = ""
    @info = {} of String => JSON::Any
    @version = ""
    @image : JSON::Any? = nil
    @state = "started"
    @restart = false
    @recreate = false
    @container_diff : JSON::Any? = nil

    def execute : PluginResult
      @check_mode = true?(@params["_ansible_check_mode"]?)
      @diff_mode = true?(@params["_ansible_diff"]?)
      result = begin
        if err = prepare_and_validate
          err
        else
          state = PC.python_str(@values["state"]?)
          if ["present", "created"].includes?(state) &&
             !PC.py_truthy?(@values["force_restart"]?) &&
             !PC.py_truthy?(@values["image"]?)
            fail_result("State '#{state}' required image to be configured!")
          else
            run_manager
          end
        end
      rescue ex : ModuleFailure
        ex.result
      rescue ex : BuilderFailure
        fail_result(ex.message || "")
      rescue ex : PC::BuildCrash
        PluginResult.module_crash(ex.message || "")
      rescue ex : ConvError
        fail_result(ex.message || "")
      end
      attach_alias_warnings(result)
      censor(result)
    end

    # AnsibleModule._handle_aliases warns once for every option the task
    # spelled under both its canonical name and an alias; the warning lands
    # in the result's warnings list (and on the console) before the module
    # body runs.
    private def attach_alias_warnings(result : PluginResult) : PluginResult
      return result if ModuleCrashWording.crash_msg?(result.msg)
      warnings = [] of String
      SPEC.each do |canonical, aliases|
        present = @params.has_key?(canonical)
        aliases.each do |alias_name|
          next unless @params.has_key?(alias_name)
          if present
            warnings << "Both option #{canonical} and its alias #{alias_name} are set."
          end
          present = true
        end
      end
      return result if warnings.empty?
      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      result.extra["warnings"] = JSON::Any.new(warnings.map { |text| JSON::Any.new(text) } + existing.to_a)
      result
    end

    # ------------------------------------------------------------------
    # AnsibleModule argument-spec validation and type conversion
    # ------------------------------------------------------------------
    private def internal_param_key?(key : String) : Bool
      key.starts_with?("_ansible_") || INTERNAL_PARAM_KEYS.includes?(key) || key.starts_with?("__")
    end

    private def supplied_raw_value(key : String) : JSON::Any
      return JSON::Any.new(nil) if explicit_null_param?(key)
      if native = non_string_param(key)
        return native
      end
      if members = non_string_member_list(key)
        return JSON::Any.new(members)
      end
      JSON::Any.new(@params[key]? || "")
    end

    private def prepare_and_validate : PluginResult? # ameba:disable Metrics/CyclomaticComplexity
      supplied_keys = @params.keys.reject { |key| internal_param_key?(key) }.sort!
      raw = {} of String => JSON::Any
      ordered = [] of String
      supplied_keys.each do |key|
        raw[key] = supplied_raw_value(key)
        ordered << key
      end

      # _handle_aliases runs before every other check: an alias present
      # overwrites its canonical key and, when canonical was absent, adds
      # that key at the end in argument_spec order.
      SPEC.each do |canonical, aliases|
        aliases.each do |alias_name|
          next unless raw.has_key?(alias_name)
          ordered << canonical unless raw.has_key?(canonical)
          raw[canonical] = raw[alias_name]
        end
      end

      # _list_no_log_values' suboption dict conversion runs first and its
      # error is BARE check_type_dict wording, before required/mutex.
      if raw.has_key?("log_opt") && !raw["log_opt"].raw.nil?
        if err = validate_log_opt_no_log(raw["log_opt"])
          return err
        end
      end

      if raw.has_key?("no_hosts") && raw.has_key?("etc_hosts")
        return fail_result("parameters are mutually exclusive: no_hosts|etc_hosts")
      end

      # First _set_defaults pass: options with non-null defaults exist
      # before required/type/choices checks.
      SPEC.each_key do |key|
        if !raw.has_key?(key) && (default = DEFAULTS[key]?)
          raw[key] = JSON.parse(default.to_json)
          ordered << key
        end
      end

      unless raw.has_key?("name")
        return missing_required_error(["name"])
      end

      begin
        SPEC.each_key do |key|
          next unless raw.has_key?(key)
          value = raw[key]
          required = key == "name"
          default_nil = !DEFAULTS.has_key?(key)
          if value.raw.nil? && !required && default_nil
            next
          end
          raw[key] = convert_param(key, PARAM_TYPES[key], value)
        end
      rescue ex : ConvError
        return fail_result(ex.message || "")
      end

      SPEC.each_key do |key|
        choices = CHOICES[key]?
        next unless choices
        next unless raw.has_key?(key)
        if err = validate_choice_value(key, choices, raw[key])
          return err
        end
      end

      # Second _set_defaults pass adds the remaining None-valued keys.
      SPEC.each_key do |key|
        unless raw.has_key?(key)
          raw[key] = JSON::Any.new(nil)
          ordered << key
        end
      end

      @param_order = ordered
      @values = {} of String => JSON::Any
      SPEC.each_key do |key|
        @values[key] = raw[key] if raw.has_key?(key)
      end

      if secrets = @values["secrets"]?
        if arr = secrets.as_a?
          arr.each do |item|
            text = PC.python_str(item)
            @secret_values << text unless item.raw.nil? || text.empty?
          end
        end
      end

      validate_unsupported(raw)
    end

    private def validate_unsupported(raw : Hash(String, JSON::Any)) : PluginResult?
      legal = Set(String).new
      SPEC.each do |canonical, aliases|
        legal << canonical
        aliases.each { |alias_name| legal << alias_name }
      end
      unsupported = [] of String
      raw.each_key do |key|
        next if legal.includes?(key)
        unsupported << key
      end
      if log_opt = raw["log_opt"]?
        if lh = log_opt.as_h?
          lh.each_key do |subkey|
            unsupported << "log_opt.#{subkey}" unless LOG_OPT_SUBOPTIONS.includes?(subkey)
          end
        end
      end
      return nil if unsupported.empty?
      if parents = unsupported.compact_map { |key| key.includes?(".") ? key.split(".").first : nil }
        if parents.size == unsupported.size && parents.uniq.size == 1 && parents.first == "log_opt"
          spec = LOG_OPT_SUBOPTIONS.to_h { |key| {key, [] of String} }
          return unsupported_params_error("containers.podman.podman_container", unsupported, spec)
        end
      end
      unsupported_params_error("containers.podman.podman_container", unsupported, SPEC)
    end

    private def validate_log_opt_no_log(value : JSON::Any) : PluginResult?
      case raw = value.raw
      when String
        begin
          parse_dict_string(raw)
        rescue ex : ConvError
          return fail_result(ex.message || "")
        end
      when Array
        raw.each do |element|
          case eraw = element.raw
          when String
            begin
              parse_dict_string(eraw)
            rescue ex : ConvError
              return fail_result(ex.message || "")
            end
          when Hash
            # Mapping elements pass this pass.
          else
            return fail_result(
              "Value '#{PC.python_str(element)}' in the sub parameter field 'log_opt' must be a dict, not '#{native_type_name(element)}'")
          end
        end
      end
      nil
    end

    private def native_type_name(value : JSON::Any) : String
      case value.raw
      when Nil          then "NoneType"
      when Bool         then "bool"
      when Int64, Int32 then "int"
      when Float64      then "float"
      when String       then "str"
      when Array        then "list"
      when Hash         then "dict"
      else                   "str"
      end
    end

    private def param_type_error(param : String, raw : JSON::Any, wanted : String, detail : String) : ConvError
      ConvError.new("argument '#{param}' is of type #{native_type_name(raw)} and we were unable to convert to #{wanted}: #{detail}")
    end

    private def convert_param(param : String, type : String, raw : JSON::Any) : JSON::Any
      case type
      when "str"
        JSON::Any.new(check_type_str(raw))
      when "path"
        JSON::Any.new(expand_tilde(expand_dollar_vars(check_type_str(raw))))
      when "raw"
        raw
      when "list"
        converted = to_list(param, raw)
        if param == "env_file"
          converted = converted.map { |item| JSON::Any.new(expand_tilde(expand_dollar_vars(check_type_str(item)))) }
        else
          converted = converted.map { |item| JSON::Any.new(check_type_str(item)) }
        end
        JSON::Any.new(converted)
      when "dict"
        JSON::Any.new(to_dict(param, raw))
      when "int"
        to_int_value(param, raw)
      when "bool"
        JSON::Any.new(to_bool_value(param, raw))
      else
        raw
      end
    end

    private def check_type_str(value : JSON::Any) : String
      case raw = value.raw
      when Nil    then ""
      when String then raw
      else             PC.python_str(value)
      end
    end

    private def to_list(param : String, raw : JSON::Any) : Array(JSON::Any)
      case value = raw.raw
      when Array
        raw.as_a
      when String
        value.split(',', remove_empty: false).map { |part| JSON::Any.new(part) }
      when Bool
        [JSON::Any.new(value ? "True" : "False")]
      when Int64, Int32, Float64
        [JSON::Any.new(PC.python_str(raw))]
      else
        raise param_type_error(param, raw, "list", "#{python_class_repr(raw)} cannot be converted to a list")
      end
    end

    private def python_class_repr(value : JSON::Any) : String
      "<class '#{native_type_name(value)}'>"
    end

    private def to_dict(param : String, raw : JSON::Any) : Hash(String, JSON::Any)
      case value = raw.raw
      when Hash
        raw.as_h
      when String
        begin
          parse_dict_string(value)
        rescue ex : ConvError
          raise param_type_error(param, raw, "dict", ex.message || "")
        end
      else
        raise param_type_error(param, raw, "dict", "#{python_class_repr(raw)} cannot be converted to a dict")
      end
    end

    private def parse_dict_string(value : String) : Hash(String, JSON::Any) # ameba:disable Metrics/CyclomaticComplexity
      if value.starts_with?("{")
        begin
          parsed = JSON.parse(value)
          if hash = parsed.as_h?
            return hash
          end
        rescue
        end
        # Python falls back to ast.literal_eval for a dict literal that is
        # not strict JSON (single-quoted keys/values).
        if literal = python_literal_dict(value)
          return literal
        end
        raise ConvError.new("unable to evaluate string as dictionary")
      elsif value.includes?("=")
        fields = [] of String
        buffer = String::Builder.new
        in_quote : Char? = nil
        in_escape = false
        value.strip.each_char do |char|
          if in_escape
            buffer << char
            in_escape = false
          elsif char == '\\'
            in_escape = true
          elsif !in_quote && (char == '\'' || char == '"')
            in_quote = char
          elsif in_quote && in_quote == char
            in_quote = nil
          elsif !in_quote && (char == ',' || char == ' ')
            field = buffer.to_s
            fields << field unless field.empty?
            buffer = String::Builder.new
          else
            buffer << char
          end
        end
        field = buffer.to_s
        fields << field unless field.empty?
        result = {} of String => JSON::Any
        fields.each do |part|
          key, sep, val = part.partition("=")
          if sep.empty?
            raise ConvError.new("unable to evaluate string in the \"key=value\" format as dictionary")
          end
          result[key] = JSON::Any.new(val)
        end
        result
      else
        raise ConvError.new("dictionary requested, could not parse JSON or key=value")
      end
    end

    # Minimal ast.literal_eval dict support for single-quoted mappings.
    private def python_literal_dict(value : String) : Hash(String, JSON::Any)?
      inner = value.strip
      return nil unless inner.starts_with?("{") && inner.ends_with?("}")
      body = inner[1...-1].strip
      return {} of String => JSON::Any if body.empty?
      result = {} of String => JSON::Any
      body.scan(/(['"])(.*?)\1\s*:\s*(['"])(.*?)\3/) do |match|
        result[match[2]] = JSON::Any.new(match[4])
      end
      result.empty? ? nil : result
    rescue
      nil
    end

    private def to_int_value(param : String, raw : JSON::Any) : JSON::Any
      case value = raw.raw
      when Int64, Int32
        JSON::Any.new(value.to_i64)
      when Bool
        raw
      when Float64
        if value == value.trunc
          JSON::Any.new(value.to_i64)
        else
          raise param_type_error(param, raw, "int", "\"#{PC.python_str(raw)}\" cannot be converted to an int")
        end
      when String
        stripped = value.strip
        if digits = Krikri.bigint_digits(value)
          if parsed = digits.to_i64?
            JSON::Any.new(parsed)
          else
            JSON::Any.new(digits)
          end
        elsif int_string = strict_int_value(stripped)
          JSON::Any.new(int_string)
        else
          raise param_type_error(param, raw, "int", "\"#{PC.python_repr(raw)}\" cannot be converted to an int")
        end
      else
        raise param_type_error(param, raw, "int", "\"#{PC.python_repr(raw)}\" cannot be converted to an int")
      end
    end

    # Decimal-based conversion: Python's Decimal accepts the same numeric
    # syntax check_type_int uses (including underscores) and requires the
    # value to have no fractional part.
    private def strict_int_value(text : String) : String?
      cleaned = text
      return nil if cleaned.empty?
      begin
        bd = BigDecimal.new(cleaned)
        big = bd.to_big_i
        return nil unless bd == BigDecimal.new(big)
        digits = big.to_s
        if parsed = digits.to_i64?
          return parsed.to_s
        end
        digits
      rescue
        # int() accepts underscores in numeric literals; Decimal does not.
        if cleaned.matches?(/\A[+-]?[0-9](?:_?[0-9])*\z/)
          digits = cleaned.delete('_')
          begin
            bd = BigDecimal.new(digits)
            return bd.to_big_i.to_s if bd == BigDecimal.new(bd.to_big_i)
          rescue
          end
        end
        nil
      end
    end

    private def to_bool_value(param : String, raw : JSON::Any) : Bool
      case value = raw.raw
      when Bool
        value
      when Nil
        raise param_type_error(param, raw, "bool", "<class 'NoneType'> cannot be converted to a bool")
      when String
        normalized = value.downcase.strip
        return true if PluginHelpers::BoolConversion::TRUE_STRINGS.includes?(normalized)
        return false if PluginHelpers::BoolConversion::FALSE_STRINGS.includes?(normalized)
        raise param_type_error(param, raw, "bool", PluginHelpers::BoolConversion.detail(value))
      when Int64, Int32
        return true if value == 1
        return false if value == 0
        raise param_type_error(param, raw, "bool", PluginHelpers::BoolConversion.detail(PC.python_str(raw)))
      when Float64
        return true if value == 1.0
        return false if value == 0.0
        raise param_type_error(param, raw, "bool", PluginHelpers::BoolConversion.detail(PC.python_str(raw)))
      else
        raise param_type_error(param, raw, "bool", "<class '#{native_type_name(raw)}'> cannot be converted to a bool")
      end
    end

    private def validate_choice_value(param : String, allowed : Array(String), value : JSON::Any) : PluginResult?
      if arr = value.as_a?
        diff = arr.map { |item| PC.python_str(item) }.reject { |item| allowed.includes?(item) }
        return nil if diff.empty?
        return fail_result("value of #{param} must be one or more of: #{allowed.join(", ")}. Got no match for: #{diff.join(", ")}")
      end
      text = PC.python_str(value)
      return nil if allowed.includes?(text)
      if bool_choice_rewrite?(text, allowed)
        return nil
      end
      fail_result("value of #{param} must be one of: #{allowed.join(", ")}, got: #{text}")
    end

    private def fail_result(msg : String, extra : Hash(String, JSON::Any)? = nil) : PluginResult
      result = PluginResult.new(changed: false, failed: true, msg: msg)
      extra.try &.each { |key, value| result.extra[key] = value }
      result
    end

    private def json_strings(values : Array(String)) : JSON::Any
      JSON::Any.new(values.map { |value| JSON::Any.new(value) })
    end

    # ------------------------------------------------------------------
    # PodmanManager / PodmanContainer / podman CLI
    # ------------------------------------------------------------------
    private def run_manager : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      executable = PC.python_str(@values["executable"]?)
      bin_ok = remote_exec("command -v #{Shell.quote_arg(executable)}", force_shell: true)
      if bin_ok[:exit_code] != 0
        return fail_result(missing_executable_message(executable))
      end

      @image = @values["image"]?
      @state = PC.python_str(@values["state"]?)
      disable_pull = ["quadlet", "absent"].includes?(@state) || @values["pull"]?.try(&.as_s?) == "never"
      unless disable_pull
        pulled_actions = ensure_image_available(@image)
        pulled_actions.each { |entry| @actions << entry }
      end
      @restart = @values["force_restart"]?.try(&.as_bool?) || false
      @recreate = @values["recreate"]?.try(&.as_bool?) || false
      if gs = @values["generate_systemd"]?.try(&.as_h?)
        if PC.py_truthy?(gs["new"]?)
          @values["rm"] = JSON::Any.new(true)
        end
      end

      container_init

      case @state
      when "present", "created"
        make_created
      when "started"
        make_started
      when "absent"
        make_absent
      when "stopped"
        make_stopped
      when "quadlet"
        make_quadlet
      else
        fail_result("value of state must be one of: absent, present, stopped, started, created, quadlet, got: #{@state}")
      end
    end

    private def executable : String
      PC.python_str(@values["executable"]?)
    end

    private def container_name : String
      PC.python_str(@values["name"]?)
    end

    private def run_podman(argv : Array(String), expand : Bool = true) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      args = argv.map do |arg|
        if expand
          expand_tilde(expand_dollar_vars(arg))
        else
          arg
        end
      end
      command = args.map { |arg| Shell.quote_arg(arg) }.join(" ")
      remote_exec(command, force_shell: true)
    end

    private def container_init : Nil
      @info = get_info
      @version = get_podman_version
    end

    private def get_info : Hash(String, JSON::Any)
      result = run_podman([executable, "container", "inspect", container_name])
      return {} of String => JSON::Any unless result[:exit_code] == 0
      arr = parse_json_array(result[:stdout])
      raise ModuleFailure.new(PluginResult.module_crash("list index out of range")) if arr.empty?
      arr[0].as_h? || {} of String => JSON::Any
    end

    # json.loads(out) as the module body calls it: a malformed body is an
    # uncaught Python exception, so its JSONDecodeError text is the crash
    # detail. An empty or non-array result crashes on `[0]`/indexing too.
    private def parse_json_array(text : String) : Array(JSON::Any)
      parsed = begin
        JSON.parse(text)
      rescue
        raise ModuleFailure.new(PluginResult.module_crash(Krikri::PyJson.error_message(text)))
      end
      arr = parsed.as_a?
      unless arr
        raise ModuleFailure.new(PluginResult.module_crash("#{native_type_name(parsed)} indices must be integers, not str"))
      end
      arr
    end

    private def get_image_info : JSON::Any
      if PC.py_truthy?(@values["rootfs"]?)
        return JSON::Any.new({"Id" => @image || JSON::Any.new(nil)})
      end
      image_str = PC.python_str(@image).gsub("docker://", "")
      result = run_podman([executable, "image", "inspect", image_str])
      return JSON::Any.new({} of String => JSON::Any) unless result[:exit_code] == 0
      arr = parse_json_array(result[:stdout])
      raise ModuleFailure.new(PluginResult.module_crash("list index out of range")) if arr.empty?
      arr[0]
    end

    private def get_podman_version : String
      result = run_podman([executable, "--version"])
      version_out = result[:stdout]
      if result[:exit_code] != 0 || version_out.empty? || !version_out.includes?("version")
        raise ModuleFailure.new(fail_result("#{executable} run failed!"))
      end
      idx = version_out.index("version") || 0
      rest = version_out[(idx + "version".size)..]
      if next_idx = rest.index("version")
        rest = rest[0...next_idx]
      end
      rest.strip
    end

    private def exists? : Bool
      !@info.empty?
    end

    private def running? : Bool
      return false unless exists?
      state = @info["State"]?.try(&.as_h?)
      return false unless state
      PC.py_truthy?(state["Running"]?)
    end

    private def stopped? : Bool
      exists? && !running?
    end

    private def auto_remove? : Bool
      hc = @info["HostConfig"]?.try(&.as_h?)
      hc ? PC.py_truthy?(hc["AutoRemove"]?) : false
    end

    private def ensure_image_available(image : JSON::Any?) : Array(String) # ameba:disable Metrics/CyclomaticComplexity
      actions = [] of String
      exec = executable
      is_rootfs = PC.py_truthy?(@values["rootfs"]?)
      if is_rootfs
        image_text = PC.python_str(image)
        if image.nil? || image.raw.nil? || !File.exists?(image_text) || !Dir.exists?(image_text)
          raise ModuleFailure.new(fail_result("Image rootfs doesn't exist #{image_text}"))
        end
        return actions
      end
      return actions unless PC.py_truthy?(image)
      image_text = PC.python_str(image)
      exists_cmd = [exec, "image", "exists", image_text]
      exists_res = run_podman(exists_cmd)
      return actions if exists_res[:exit_code] == 0
      pull_cmd = [exec, "image", "pull", image_text]
      tls_verify = @values["tls_verify"]?
      if tls_verify && tls_verify.as_bool? == false
        pull_cmd << "--tls-verify=false"
      end
      if PC.py_truthy?(@values["authfile"]?)
        pull_cmd << "--authfile" << PC.python_str(@values["authfile"]?)
      end
      if PC.py_truthy?(@values["arch"]?)
        pull_cmd << "--arch=#{PC.python_str(@values["arch"]?)}"
      end
      if PC.py_truthy?(@values["decryption_key"]?)
        pull_cmd << "--decryption-key=#{PC.python_str(@values["decryption_key"]?)}"
      end
      if PC.py_truthy?(@values["platform"]?)
        pull_cmd << "--platform=#{PC.python_str(@values["platform"]?)}"
      end
      if PC.py_truthy?(@values["os"]?)
        pull_cmd << "--os=#{PC.python_str(@values["os"]?)}"
      end
      if PC.py_truthy?(@values["variant"]?)
        pull_cmd << "--variant=#{PC.python_str(@values["variant"]?)}"
      end
      pull_res = run_podman(pull_cmd)
      if pull_res[:exit_code] != 0
        raise ModuleFailure.new(fail_result("Can't pull image #{image_text}",
          {"stdout" => JSON::Any.new(pull_res[:stdout]), "stderr" => JSON::Any.new(pull_res[:stderr])}))
      end
      actions << "pulled image #{image_text}"
      actions
    end

    private def perform_action(action : String) : Nil
      builder = PC::CommandBuilder.new(action, @values, @param_order, @version,
        ->(message : String) : NoReturn { raise BuilderFailure.new(message) })
      cmd = builder.build
      full_cmd = ([executable] + cmd).join(" ")
      @container_actions << full_cmd
      return if @check_mode
      action_res = run_podman([executable, "container"] + cmd, expand: false)
      @stdout = action_res[:stdout]
      @stderr = action_res[:stderr]
      if action_res[:exit_code] != 0
        raise ModuleFailure.new(fail_result(
          "Container #{container_name} exited with code #{action_res[:exit_code]} when #{action}ed",
          {"stdout" => JSON::Any.new(action_res[:stdout]), "stderr" => JSON::Any.new(action_res[:stderr])}))
      end
    end

    private def run_container : Nil
      perform_action("run")
    end

    private def delete_container : Nil
      perform_action("delete")
    end

    private def stop_container : Nil
      perform_action("stop")
    end

    private def start_container : Nil
      perform_action("start")
    end

    private def restart_container : Nil
      perform_action("restart")
    end

    private def create_container : Nil
      perform_action("create")
    end

    private def recreate_container : Nil
      stop_container if running?
      delete_container unless auto_remove?
      create_container
    end

    private def recreate_run : Nil
      stop_container if running?
      delete_container unless auto_remove?
      run_container
    end

    private def get_diff_check : PC::Diff
      PC::Diff.new(@values, JSON::Any.new(@info), get_image_info, @version, @diff_mode)
    end

    private def different? : Bool
      diff = get_diff_check
      result = diff.different
      if @diff_mode && result
        diffs = diff.diff_json
        before_h = diffs["before"]?.try(&.as_h?)
        after_h = diffs["after"]?.try(&.as_h?)
        if before_h && after_h && !before_h.empty? && !after_h.empty?
          before = before_h.keys.sort!.map { |key| "#{key} - #{PC.python_str(before_h[key])}" }.join("\n") + "\n"
          after = after_h.keys.sort!.map { |key| "#{key} - #{PC.python_str(after_h[key])}" }.join("\n") + "\n"
          @container_diff = JSON::Any.new({"before" => JSON::Any.new(before), "after" => JSON::Any.new(after)})
        end
      end
      result
    end

    private def make_started : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      unless PC.py_truthy?(@image)
        unless exists?
          raise ModuleFailure.new(fail_result("Cannot start container when image is not specified!"))
        end
        if @restart
          restart_container
          @actions << "restarted #{container_name}"
        else
          start_container
          @actions << "started #{container_name}"
        end
        return update_container_result(true)
      end
      if exists? && @restart
        if running?
          restart_container
          @actions << "restarted #{container_name}"
        else
          start_container
          @actions << "started #{container_name}"
        end
        return update_container_result(true)
      end
      if running? && (different? || @recreate)
        recreate_run
        @actions << "recreated #{container_name}"
        return update_container_result(true)
      elsif running? && !different?
        if @restart
          restart_container
          @actions << "restarted #{container_name}"
          return update_container_result(true)
        end
        return update_container_result(false)
      elsif !exists?
        run_container
        @actions << "started #{container_name}"
        return update_container_result(true)
      elsif stopped? && (different? || @recreate)
        recreate_run
        @actions << "recreated #{container_name}"
        return update_container_result(true)
      elsif stopped? && !different?
        start_container
        @actions << "started #{container_name}"
        return update_container_result(true)
      end
      update_container_result(false)
    end

    private def make_created : PluginResult
      if !exists? && !PC.py_truthy?(@image)
        raise ModuleFailure.new(fail_result("Cannot create container when image is not specified!"))
      end
      unless exists?
        create_container
        @actions << "created #{container_name}"
        return update_container_result(true)
      end
      if different? || @recreate
        recreate_container
        @actions << "recreated #{container_name}"
        if running?
          start_container
          @actions << "started #{container_name}"
        end
        return update_container_result(true)
      elsif @restart
        if running?
          restart_container
          @actions << "restarted #{container_name}"
        else
          start_container
          @actions << "started #{container_name}"
        end
        return update_container_result(true)
      end
      update_container_result(false)
    end

    private def make_stopped : PluginResult
      if !exists? && !PC.py_truthy?(@image)
        raise ModuleFailure.new(fail_result("Cannot create container when image is not specified!"))
      end
      unless exists?
        create_container
        @actions << "created #{container_name}"
        return update_container_result(true)
      end
      if stopped?
        return update_container_result(false)
      elsif running?
        stop_container
        @actions << "stopped #{container_name}"
        return update_container_result(true)
      end
      update_container_result(false)
    end

    private def make_absent : PluginResult
      changed = false
      if exists?
        delete_systemd
        delete_container
        @actions << "deleted #{container_name}"
        changed = true
      end
      result = PluginResult.new(changed: changed, failed: false, failed_flag: false)
      result.key_order = KEY_ORDER
      result.extra["actions"] = json_strings(@actions)
      result.extra["container"] = JSON::Any.new({} of String => JSON::Any)
      result.extra["podman_actions"] = json_strings(@container_actions)
      result
    end

    private def make_quadlet : PluginResult
      changed, diff = create_quadlet_state
      result = PluginResult.new(changed: changed, failed: false, failed_flag: false)
      result.key_order = KEY_ORDER
      result.extra["actions"] = json_strings(@actions)
      result.extra["container"] = JSON::Any.new({} of String => JSON::Any)
      result.diff = diff if diff
      result
    end

    private def update_container_result(changed : Bool) : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      facts = changed ? get_info : @info
      stdout_text = @stdout
      stderr_text = @stderr
      result = PluginResult.new(changed: changed, failed: false, failed_flag: false)
      result.key_order = KEY_ORDER
      result.extra["actions"] = json_strings(@actions)
      result.extra["container"] = JSON::Any.new(facts)
      result.extra["podman_actions"] = json_strings(@container_actions)
      result.extra["stdout"] = JSON::Any.new(stdout_text)
      result.extra["stderr"] = JSON::Any.new(stderr_text)
      result.diff = @container_diff if @container_diff
      if PC.py_truthy?(@values["debug"]?)
        result.extra["podman_version"] = JSON::Any.new(@version)
      end
      sysd = generate_systemd
      sysd_changed = sysd[:changed]
      result.changed = changed || sysd_changed
      result.extra["podman_systemd"] = sysd[:systemd]
      if sysd_diff = sysd[:diff]
        if sdh = sysd_diff.as_h?
          unless sdh.empty?
            if existing = result.diff
              eh = existing.as_h? || {} of String => JSON::Any
              before = (eh["before"]?.try(&.as_s?) || "") + (sdh["before"]?.try(&.as_s?) || "")
              after = (eh["after"]?.try(&.as_s?) || "") + (sdh["after"]?.try(&.as_s?) || "")
              result.diff = JSON::Any.new({"before" => JSON::Any.new(before), "after" => JSON::Any.new(after)})
            else
              result.diff = sysd_diff
            end
          end
        end
      end
      quadlet_content = PC::QuadletBuilder.new(@values).content
      result.extra["podman_quadlet"] = JSON::Any.new(quadlet_content)
      result
    end

    private def sysconf : Hash(String, JSON::Any)
      @values["generate_systemd"]?.try(&.as_h?) || {} of String => JSON::Any
    end

    private def run_generate_systemd_command : NamedTuple(exit_code: Int32, stdout: String, stderr: String) # ameba:disable Metrics/CyclomaticComplexity
      command = [executable, "generate", "systemd", container_name, "--format", "json"]
      conf = sysconf
      gt4ver = PC.loose_version_compare(@version, "4.0.0") >= 0
      if PC.py_truthy?(conf["restart_policy"]?)
        policy = PC.python_str(conf["restart_policy"]?)
        unless %w[no on-success on-failure on-abnormal on-watchdog on-abort always].includes?(policy)
          raise ModuleFailure.new(fail_result(
            "Restart policy for systemd unit file is \"#{policy}\" and must be one of: " \
            "\"no\", \"on-success\", \"on-failure\", \"on-abnormal\", \"on-watchdog\", \"on-abort\", or \"always\""))
        end
        command << "--restart-policy" << policy
      end
      if conf.has_key?("restart_sec") && !conf["restart_sec"].raw.nil?
        command << "--restart-sec=#{PC.python_str(conf["restart_sec"])}"
      end
      stop_timeout = conf["stop_timeout"]?
      time_val = conf["time"]?
      if (stop_timeout && !stop_timeout.raw.nil?) || (time_val && !time_val.raw.nil?)
        arg_name = gt4ver ? "stop-timeout" : "time"
        arg_value = (stop_timeout && !stop_timeout.raw.nil?) ? stop_timeout : time_val
        command << "--#{arg_name}=#{PC.python_str(arg_value)}"
      end
      if st = conf["start_timeout"]?
        unless st.raw.nil?
          command << "--start-timeout=#{PC.python_str(st)}"
        end
      end
      command << "--no-header" if PC.py_truthy?(conf["no_header"]?)
      names = conf.has_key?("names") ? PC.py_truthy?(conf["names"]) : true
      command << "--name" if names
      command << "--new" if PC.py_truthy?(conf["new"]?)
      if cp = conf["container_prefix"]?
        unless cp.raw.nil?
          command << "--container-prefix=#{PC.python_str(cp)}"
        end
      end
      if pp = conf["pod_prefix"]?
        unless pp.raw.nil?
          command << "--pod-prefix=#{PC.python_str(pp)}"
        end
      end
      if sep = conf["separator"]?
        unless sep.raw.nil?
          command << "--separator=#{PC.python_str(sep)}"
        end
      end
      {"after", "wants", "requires"}.each do |param|
        val = conf[param]?
        next if val.nil? || val.raw.nil?
        if s = val.as_s?
          command << "--#{param}=#{s}"
        elsif arr = val.as_a?
          arr.each { |item| command << "--#{param}=#{PC.python_str(item)}" }
        else
          command << "--#{param}=#{PC.python_str(val)}"
        end
      end
      {"after", "wants", "requires"}.each do |param|
        val = conf[param]?
        if val && !val.raw.nil? && !gt4ver
          raise ModuleFailure.new(fail_result(
            "Systemd parameter '#{param}' is supported from podman version 4 only! Current version is #{@version}"))
        end
      end
      run_podman(command)
    end

    private def format_systemd_diff_side(value : JSON::Any?) : String
      return "" if value.nil?
      if arr = value.as_a?
        arr.map { |item| PC.python_str(item) }.join("\n")
      else
        PC.python_str(value) + "\n"
      end
    end

    private def generate_systemd : NamedTuple(changed: Bool, systemd: JSON::Any, diff: JSON::Any) # ameba:disable Metrics/CyclomaticComplexity
      conf = sysconf
      result_changed = false
      systemd_value = JSON::Any.new({} of String => JSON::Any)
      diff_value = JSON::Any.new({} of String => JSON::Any)
      res = run_generate_systemd_command
      if res[:exit_code] != 0
        if PC.py_truthy?(JSON::Any.new(conf))
          raise ModuleFailure.new(fail_result("Error generating systemd: #{res[:stderr]}"))
        end
        return {changed: false, systemd: systemd_value, diff: diff_value}
      end
      begin
        data = begin
          JSON.parse(res[:stdout])
        rescue
          raise ConvError.new(Krikri::PyJson.error_message(res[:stdout]))
        end
        systemd_value = data
        if path_any = conf["path"]?
          if PC.py_truthy?(path_any)
            full_path = expand_tilde(PC.python_str(path_any))
            unless File.exists?(full_path) || Dir.exists?(full_path)
              Dir.mkdir_p(full_path)
              result_changed = true
            end
            unless Dir.exists?(full_path)
              raise ModuleFailure.new(fail_result(
                "Path #{full_path} is not a directory! Can not save systemd unit files there!"))
            end
            data_h = data.as_h? || raise ConvError.new("'#{native_type_name(data)}' object has no attribute 'items'")
            before_h = {} of String => JSON::Any
            after_h = {} of String => JSON::Any
            data_h.each do |raw_file_name, file_content|
              file_name = raw_file_name + ".service"
              full_file = File.join(full_path, file_name)
              content_text = PC.python_str(file_content)
              unless File.exists?(full_file)
                result_changed = true
                key = "systemd_#{file_name}.service"
                before_h[key] = JSON::Any.new("")
                after_h[key] = JSON::Any.new(content_text)
              else
                if d = PC.compare_systemd_file_content(full_file, content_text)
                  result_changed = true
                  key = "systemd_#{file_name}.service"
                  before_h[key] = JSON::Any.new(format_systemd_diff_side(d[0]))
                  after_h[key] = JSON::Any.new(format_systemd_diff_side(d[1]))
                end
              end
              File.write(full_file, content_text)
            end
            before_lines = before_h.compact_map do |key, value|
              text = PC.python_str(value)
              text.includes?("PIDFile") ? nil : "#{key} - #{text}"
            end.join("\n").strip
            after_lines = after_h.compact_map do |key, value|
              text = PC.python_str(value)
              text.includes?("PIDFile") ? nil : "#{key} - #{text}"
            end.join("\n").strip
            if !before_lines.empty? || !after_lines.empty?
              diff_value = JSON::Any.new({"before" => JSON::Any.new(before_lines + "\n"),
                                          "after"  => JSON::Any.new(after_lines + "\n")})
            else
              diff_value = JSON::Any.new({} of String => JSON::Any)
            end
          end
        end
        {changed: result_changed, systemd: systemd_value, diff: diff_value}
      rescue ex : ModuleFailure
        raise ex
      rescue ex : Exception
        if PC.py_truthy?(JSON::Any.new(conf))
          raise ModuleFailure.new(fail_result("Error writing systemd: #{ex.message}"))
        end
        {changed: false, systemd: systemd_value, diff: diff_value}
      end
    end

    private def delete_systemd : Nil
      conf = sysconf
      unless PC.py_truthy?(conf["path"]?)
        return
      end
      res = run_generate_systemd_command
      return if res[:exit_code] != 0
      begin
        data = JSON.parse(res[:stdout])
        data_h = data.as_h? || return
        dir = expand_tilde(PC.python_str(conf["path"]?))
        data_h.each_key do |raw_file_name|
          file_name = raw_file_name + ".service"
          path = File.join(dir, file_name)
          File.delete(path) if File.exists?(path)
        end
      rescue
        # delete_systemd logs and returns on any error; it never fails the task.
        return
      end
    end

    private def default_quadlet_dir : String
      if LibC.getuid == 0
        "/etc/containers/systemd/"
      else
        expand_tilde("~/.config/containers/systemd/")
      end
    end

    private def check_quadlet_directory(dir : String) : Nil
      unless Dir.exists?(dir)
        begin
          Dir.mkdir_p(dir)
        rescue ex : Exception
          raise ModuleFailure.new(fail_result("Directory for quadlet_file can't be created: #{ex.message}"))
        end
      end
      unless LibC.access(dir, LibC::W_OK) == 0
        raise ModuleFailure.new(fail_result("Directory for quadlet_file is not writable: #{dir}"))
      end
    end

    private def resolve_quadlet_mode(raw : JSON::Any?, path : String) : Int32?
      return nil if raw.nil? || raw.raw.nil?
      if int_val = raw.as_i64?
        return int_val.to_i32
      end
      if text = raw.as_s?
        return text.to_i(8) if text.matches?(/\A[+-]?[0-7]{1,5}\z/)
        current = lstat_mode_bits(path) || 0
        begin
          return resolve_symbolic_mode(current, text)
        rescue InvalidModeError
          raise ModuleFailure.new(fail_result("mode must be in octal or symbolic form"))
        end
      end
      nil
    end

    # module.set_mode_if_different(path, mode, changed, diff) for the
    # quadlet path: returns true if the mode changed; fills diff with the
    # mode before/after dict when given.
    private def set_mode_if_different(path : String, mode : Int32, diff : Hash(String, JSON::Any)? = nil) : Bool
      current = lstat_mode_bits(path)
      return false unless current
      prev_mode = current & 0o7777
      if prev_mode != mode
        if diff
          before = (diff["before"]?.try(&.as_h?) || {} of String => JSON::Any).dup
          after = (diff["after"]?.try(&.as_h?) || {} of String => JSON::Any).dup
          before["mode"] = JSON::Any.new("0%03o" % prev_mode)
          after["mode"] = JSON::Any.new("0%03o" % mode)
          diff["before"] = JSON::Any.new(before)
          diff["after"] = JSON::Any.new(after)
        end
        return true if @check_mode
        begin
          File.chmod(path, mode)
        rescue ex : File::Error
          raise ModuleFailure.new(fail_result("chmod failed: #{ex.message}",
            {"path" => JSON::Any.new(path), "details" => JSON::Any.new(ex.message || "")}))
        end
        new_mode = (lstat_mode_bits(path) || 0) & 0o7777
        return new_mode != prev_mode
      end
      false
    end

    private def create_quadlet_state : {Bool, JSON::Any?} # ameba:disable Metrics/CyclomaticComplexity
      quadlet_dir = if PC.py_truthy?(@values["quadlet_dir"]?)
                      PC.python_str(@values["quadlet_dir"]?)
                    else
                      default_quadlet_dir
                    end
      unless PC.py_truthy?(@values["name"]?) || PC.py_truthy?(@values["quadlet_filename"]?)
        raise ModuleFailure.new(fail_result("Filename for container is required for creating a quadlet file."))
      end
      name = @values["name"]?.try { |value| value.raw.nil? ? nil : PC.python_str(value) }
      quad_file_name : String? = nil
      if PC.py_truthy?(@values["quadlet_filename"]?)
        quad_file_name = PC.python_str(@values["quadlet_filename"]?)
      end
      if quad_file_name && !quad_file_name.ends_with?(".container")
        quad_file_name = "#{quad_file_name}.container"
      end
      filename = quad_file_name || "#{name}.container"
      path = File.join(quadlet_dir, filename)
      check_quadlet_directory(quadlet_dir) unless @check_mode

      raw_mode = @values["quadlet_file_mode"]?
      mode = if (raw_mode.nil? || raw_mode.raw.nil?) && !File.exists?(path)
               0o640
             else
               resolve_quadlet_mode(raw_mode, path)
             end

      quadlet_content = PC::QuadletBuilder.new(@values).content
      file_diff = PC.compare_systemd_file_content(path, quadlet_content)
      if file_diff
        unless @check_mode
          File.write(path, quadlet_content)
          if m = mode
            set_mode_if_different(path, m)
          end
        end
        before = format_systemd_diff_side(file_diff[0])
        after = format_systemd_diff_side(file_diff[1])
        diff = JSON::Any.new({"before" => JSON::Any.new(before), "after" => JSON::Any.new(after)})
        {true, diff}
      else
        diff_hash = {} of String => JSON::Any
        changed = false
        if (m = mode) && set_mode_if_different(path, m, diff_hash)
          changed = true
        end
        {changed, changed ? JSON::Any.new(diff_hash) : nil}
      end
    end

    # remove_values() over the finished result: a no_log secrets value is
    # censored everywhere in the result, exact matches to the placeholder
    # and substring occurrences to eight stars.
    private def censor(result : PluginResult) : PluginResult
      return result if @secret_values.empty?
      stars = "*" * 8
      result.msg = censor_string(result.msg, stars)
      result.extra.each do |key, value|
        result.extra[key] = censor_json(value, stars)
      end
      if diff = result.diff
        result.diff = censor_json(diff, stars)
      end
      result
    end

    private def censor_string(text : String, stars : String) : String
      return "VALUE_SPECIFIED_IN_NO_LOG_PARAMETER" if @secret_values.includes?(text)
      # remove_values sorts no_log strings longest-first so a secret that
      # is a substring of another cannot mask only part of the longer one.
      @secret_values.sort_by { |secret| -secret.size }.each do |secret|
        text = text.gsub(secret, stars)
      end
      text
    end

    private def censor_json(value : JSON::Any, stars : String) : JSON::Any
      case raw = value.raw
      when String
        JSON::Any.new(censor_string(raw, stars))
      when Array
        JSON::Any.new(raw.map { |item| censor_json(item, stars) })
      when Hash
        JSON::Any.new(raw.transform_values { |item| censor_json(item, stars) })
      else
        value
      end
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::PodmanContainerPlugin.new(config)
plugin.run
