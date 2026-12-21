require "json"
require "../shell"
require "./ansible_splitlines"

module Krikri
  module PluginHelpers
    # Pure logic for containers.podman.podman_container (1.17.0):
    # the podman CLI argv builder, the container-vs-task diff engine,
    # the quadlet unit writer and the small Python-compatibility helpers
    # those three depend on. The plugin binary owns validation, process
    # calls and result assembly; everything here is deterministic and can
    # be unit-tested without a container daemon.
    module PodmanContainer
      extend self

      # common.py ARGUMENTS_OPTS_DICT - the option spellings createcommand()
      # recognises in an inspected container's CreateCommand.
      ARG_OPTS_DICT = {
        "--attach"      => ["--attach", "-a"],
        "--cpu-shares"  => ["--cpu-shares", "-c"],
        "--detach"      => ["--detach", "-d"],
        "--env"         => ["--env", "-e"],
        "--hostname"    => ["--hostname", "-h"],
        "--interactive" => ["--interactive", "-i"],
        "--label"       => ["--label", "-l"],
        "--memory"      => ["--memory", "-m"],
        "--network"     => ["--network", "--net"],
        "--publish"     => ["--publish", "-p"],
        "--publish-all" => ["--publish-all", "-P"],
        "--quiet"       => ["--quiet", "-q"],
        "--tty"         => ["--tty", "-t"],
        "--user"        => ["--user", "-u"],
        "--volume"      => ["--volume", "-v"],
        "--workdir"     => ["--workdir", "-w"],
      }

      def self.none : JSON::Any
        JSON::Any.new(nil)
      end

      def self.any(value : String) : JSON::Any
        JSON::Any.new(value)
      end

      def self.any(value : Bool) : JSON::Any
        JSON::Any.new(value)
      end

      def self.any(value : Int64) : JSON::Any
        JSON::Any.new(value)
      end

      def self.any(value : Int32) : JSON::Any
        JSON::Any.new(value.to_i64)
      end

      def self.py_truthy?(value : JSON::Any?) : Bool
        return false if value.nil?
        case raw = value.raw
        when Nil          then false
        when Bool         then raw
        when Int64, Int32 then raw != 0
        when Float64      then raw != 0.0
        when String       then !raw.empty?
        when Array        then !raw.empty?
        when Hash         then !raw.empty?
        else                   true
        end
      end

      # Python's str() of a JSON-shaped value (True/False/None, list/dict
      # reprs, plain scalars).
      def self.python_str(value : JSON::Any?) : String
        return "None" if value.nil?
        case raw = value.raw
        when Nil                   then "None"
        when Bool                  then raw ? "True" : "False"
        when Int64, Int32, Float64 then raw.to_s
        when String                then raw
        when Array, Hash           then python_repr(value)
        else                            value.to_s
        end
      end

      def self.python_str(value : String) : String
        value
      end

      def self.python_repr(value : JSON::Any?) : String
        return "None" if value.nil?
        case raw = value.raw
        when Nil                   then "None"
        when Bool                  then raw ? "True" : "False"
        when Int64, Int32, Float64 then raw.to_s
        when String                then python_repr_string(raw)
        when Array
          "[" + raw.map { |item| python_repr(item) }.join(", ") + "]"
        when Hash
          "{" + raw.map { |key, item| "#{python_repr_string(key)}: #{python_repr(item)}" }.join(", ") + "}"
        else
          value.to_s
        end
      end

      def self.python_repr_string(text : String) : String
        quote = if text.includes?('\'') && !text.includes?('"')
                  '"'
                else
                  '\''
                end
        io = String::Builder.new
        io << quote
        text.each_char do |char|
          case char
          when '\\' then io << "\\\\"
          when '\n' then io << "\\n"
          when '\r' then io << "\\r"
          when '\t' then io << "\\t"
          when '\'' then io << (quote == '\'' ? "\\'" : "'")
          when '"'  then io << (quote == '"' ? "\\\"" : "\"")
          else
            io << char
          end
        end
        io << quote
        io.to_s
      end

      # Python's shlex.quote - differs from krikri's Shell.single_quote in
      # the embedded-quote spelling, which quadlet Label=Environment= lines
      # print literally.
      def self.python_shlex_quote(text : String) : String
        return "''" if text.empty?
        return text if text.matches?(/\A[A-Za-z0-9_@%+=:,.\/-]+\z/)
        replacement = String.build do |io|
          io << '\'' << '"' << '\'' << '"' << '\''
        end
        "'" + text.gsub("'", replacement) + "'"
      end

      # lower_keys() from common.py: dict KEYS lowercase recursively;
      # values and list order untouched.
      def self.lower_keys(value : JSON::Any) : JSON::Any
        case raw = value.raw
        when Array
          JSON::Any.new(raw.map { |item| lower_keys(item) })
        when Hash
          result = {} of String => JSON::Any
          raw.each { |key, item| result[key.downcase] = lower_keys(item) }
          JSON::Any.new(result)
        else
          value
        end
      end

      def self.json_equal?(a : JSON::Any?, b : JSON::Any?) : Bool # ameba:disable Metrics/CyclomaticComplexity
        a_nil = a.nil? || a.try(&.raw).nil?
        b_nil = b.nil? || b.try(&.raw).nil?
        return true if a_nil && b_nil
        return false if a_nil || b_nil
        av = a.try { |value| value }
        bv = b.try { |value| value }
        return true if av.nil? && bv.nil?
        return false if av.nil? || bv.nil?
        ar = av.try(&.raw)
        br = bv.try(&.raw)
        case {ar, br}
        when {Nil, Nil}         then true
        when {Bool, Bool}       then ar == br
        when {Int64, Int64}     then ar == br
        when {Float64, Float64} then ar == br
        when {Int64, Float64}   then ar == br
        when {Float64, Int64}   then ar == br
        when {Bool, Int64}      then (ar == true ? 1_i64 : 0_i64) == br
        when {Int64, Bool}      then ar == (br == true ? 1_i64 : 0_i64)
        when {String, String}   then ar == br
        when {Array, Array}
          aa = av.try(&.as_a) || [] of JSON::Any
          ba = bv.try(&.as_a) || [] of JSON::Any
          return false unless aa.size == ba.size
          aa.each_with_index do |item, idx|
            return false unless json_equal?(item, ba[idx])
          end
          true
        when {Hash, Hash}
          ah = av.try(&.as_h) || {} of String => JSON::Any
          bh = bv.try(&.as_h) || {} of String => JSON::Any
          return false unless ah.size == bh.size
          ah.each do |key, item|
            other = bh[key]?
            return false unless other && json_equal?(item, other)
          end
          true
        else
          false
        end
      end

      # LooseVersion ordering as used by PodmanDefaults/common.py against
      # podman --version output (numeric/alpha component runs, dotted).
      def self.loose_version_compare(a : String, b : String) : Int32
        ac = loose_version_parts(a)
        bc = loose_version_parts(b)
        limit = Math.min(ac.size, bc.size)
        limit.times do |idx|
          x = ac[idx]
          y = bc[idx]
          cmp = if x.is_a?(Int64) && y.is_a?(Int64)
                  x <=> y
                else
                  x.to_s <=> y.to_s
                end
          return cmp unless cmp == 0
        end
        ac.size <=> bc.size
      end

      private def self.loose_version_parts(version : String) : Array(Int64 | String)
        parts = [] of Int64 | String
        version.scan(/\d+|[A-Za-z]+/) do |match|
          text = match[0]
          if text.matches?(/\A\d+\z/)
            parts << text.to_i64
          else
            parts << text
          end
        end
        parts
      end

      def self.split_whitespace(text : String) : Array(String)
        text.split(/\s+/).reject(&.empty?)
      end

      # common.py createcommand(): every value recorded for one podman
      # flag in a container inspect's Config.CreateCommand.
      def self.createcommand(argument : String, info_config : Hash(String, JSON::Any), boolean_type : Bool = false) : Array(JSON::Any) # ameba:disable Metrics/CyclomaticComplexity
        create_command = info_config["createcommand"]?
        return [] of JSON::Any unless create_command.is_a?(JSON::Any)
        cr = create_command.as_a? || return [] of JSON::Any
        container_cmd = info_config["cmd"]?.try(&.as_a?)
        if container_cmd && !container_cmd.empty? && cr.size >= container_cmd.size &&
           cr[(cr.size - container_cmd.size)..] == container_cmd
          cr = cr[0, cr.size - container_cmd.size]
        end
        argument_values = ARG_OPTS_DICT[argument]? || [argument]
        all_values = [] of JSON::Any
        argument_values.each do |arg|
          cr.each_with_index do |cr_opt_any, ind|
            cr_opt = cr_opt_any.as_s? || cr_opt_any.to_s
            if arg == cr_opt
              return [JSON::Any.new(true)] if boolean_type
              if ind + 1 < cr.size
                nxt = cr[ind + 1].as_s? || cr[ind + 1].to_s
                if !nxt.starts_with?("-")
                  all_values << cr[ind + 1]
                else
                  return [JSON::Any.new(true)]
                end
              else
                return [JSON::Any.new(true)]
              end
            end
            if cr_opt.starts_with?("#{arg}=")
              all_values << JSON::Any.new(cr_opt.split("=", 2)[1])
            end
          end
        end
        all_values
      end

      # common.py diff_generic(): compare a module arg against the values
      # createcommand() found in the container's CreateCommand. Returns
      # the (before, after) operands the caller records in diff.
      def self.diff_generic(params : Hash(String, JSON::Any), info_config : Hash(String, JSON::Any), module_arg : String, cmd_arg : String, boolean_type : Bool = false) : {JSON::Any, JSON::Any} # ameba:disable Metrics/CyclomaticComplexity
        before_vals = createcommand(cmd_arg, info_config, boolean_type)
        before : JSON::Any? = before_vals.empty? ? nil : JSON::Any.new(before_vals)
        after_any : JSON::Any? = params[module_arg]?
        after_nil = after_any.nil? || after_any.try(&.raw).nil?
        before_nil = before.nil?
        after = after_nil ? nil : after_any
        if boolean_type
          b_false = !before.nil? && before.as_bool? == false
          a_false = !after_nil && after.try(&.as_bool?) == false
          if (before_nil && a_false) || (b_false && after_nil)
            return {JSON::Any.new(false), JSON::Any.new(false)}
          end
        end
        if before_nil && after_nil
          return {none, none}
        end
        if after
          case after.raw
          when Array
            after = JSON::Any.new(after.as_a.map { |item| python_str(item).downcase }.sort!.join(","))
            bv = before.try(&.as_a?)
            if bv && !bv.empty?
              before = JSON::Any.new(bv.map { |item| python_str(item).downcase }.sort!.join(","))
            else
              before = JSON::Any.new("")
            end
          when Hash
            # Python's diff_generic mutates the log_opt dict in place
            # (`after["max-size"] = after.pop("max_size")`), and that dict is
            # shared with module_params, so a later PodmanModuleParams build
            # renders the keys in the moved order.
            hash = after.as_h
            if module_arg == "log_opt" && hash.has_key?("max_size")
              if max = hash.delete("max_size")
                hash["max-size"] = max
              end
            end
            after = JSON::Any.new(
              hash.compact_map { |k, v| v.raw.nil? ? nil : "#{python_str(JSON::Any.new(k)).downcase}=#{python_str(v).downcase}" }.sort!.join(","))
            bv = before.try(&.as_a?)
            if bv && !bv.empty?
              before = JSON::Any.new(bv.map { |item| python_str(item).downcase }.sort!.join(","))
            else
              before = JSON::Any.new("")
            end
          when Bool
            after = JSON::Any.new(python_str(after).capitalize)
            if before && (bv = before.as_a?)
              if first = bv.first?
                before = JSON::Any.new(python_str(first).capitalize)
              end
            end
          when Int64, Int32
            after = JSON::Any.new(python_str(after))
            if before && (bv = before.as_a?)
              if first = bv.first?
                before = JSON::Any.new(python_str(first))
              end
            end
          else
            if before && (bv = before.as_a?)
              before = bv.empty? ? none : bv.first
            else
              before = none
            end
          end
        else
          if before && (bv = before.as_a?)
            before = if bv.size > 1
                       JSON::Any.new(bv.map { |item| python_str(item) }.sort!.join(","))
                     elsif bv.size == 1
                       bv.first
                     else
                       none
                     end
          end
        end
        {before || none, after || none}
      end

      private def self.for_truthy_before?(before : JSON::Any?) : Bool
        return false if before.nil?
        bv = before.as_a?
        return false if bv.nil?
        !bv.empty?
      end

      # common.py compare_systemd_file_content(): nil when equal, else
      # (before, after) where a missing file yields ("", content) and an
      # existing file yields two line arrays (order-insensitive set diff).
      def self.compare_systemd_file_content(path : String, content : String) : {JSON::Any, JSON::Any}?
        unless File.exists?(path)
          return {JSON::Any.new(""), JSON::Any.new(content)}
        end
        current = File.read(path)
        strip = ->(text : String) do
          AnsibleSplitlines.split(text).reject { |line| line.starts_with?("#") }.join("\n")
        end
        current_nocmnt = strip.call(current)
        wanted_nocmnt = strip.call(content)
        return nil if current_nocmnt == wanted_nocmnt
        current_lines = AnsibleSplitlines.split(current_nocmnt)
        wanted_lines = AnsibleSplitlines.split(wanted_nocmnt)
        diff_in_file = wanted_lines.reject { |line| current_lines.includes?(line) }
        diff_in_string = current_lines.reject { |line| wanted_lines.includes?(line) }
        {JSON::Any.new(diff_in_string.map { |item| JSON::Any.new(item) }),
         JSON::Any.new(diff_in_file.map { |item| JSON::Any.new(item) })}
      end

      class BuildCrash < Exception
      end

      # PodmanModuleParams.construct_command_from_params(): the argv array
      # (without the leading executable/"container") for one action.
      class CommandBuilder
        def initialize(@action : String, @params : Hash(String, JSON::Any),
                       @order : Array(String), @version : String,
                       @fail : Proc(String, NoReturn)? = nil)
        end

        def build : Array(String)
          if ["start", "stop", "delete", "restart"].includes?(@action)
            return start_stop_delete
          end
          at = @action
          cmd = [at, "--name", value_text("name")]
          @order.each do |param|
            val = @params[param]?
            next if val.nil? || val.raw.nil?
            addparam(param, cmd)
          end
          cmd << value_text("image") if @params.has_key?("image")
          command = @params["command"]?
          if PodmanContainer.py_truthy?(command)
            if arr = command.try(&.as_a?)
              arr.each { |item| cmd << PodmanContainer.python_str(item) }
            elsif str = command.try(&.as_s?)
              cmd.concat(PodmanContainer.split_whitespace(str))
            else
              crash = command.try { |value| crash_type_name(value) } || "NoneType"
              raise BuildCrash.new("'#{crash}' object has no attribute 'split'")
            end
          end
          cmd
        end

        private def start_stop_delete : Array(String) # ameba:disable Metrics/CyclomaticComplexity
          cmd = if @action == "delete"
                  ["rm"]
                else
                  [@action]
                end
          if PodmanContainer.py_truthy?(@params["attach"]?) && @action == "start"
            cmd << "--attach"
          end
          if @params["detach"]?.try(&.as_bool?) == false && @action == "start" && !cmd.includes?("--attach")
            cmd << "--attach"
          end
          if PodmanContainer.py_truthy?(@params["detach_keys"]?) && @action == "start"
            cmd << "--detach-keys" << value_text("detach_keys")
          end
          if PodmanContainer.py_truthy?(@params["sig_proxy"]?) && @action == "start"
            cmd << "--sig-proxy"
          end
          if PodmanContainer.py_truthy?(@params["stop_time"]?) && @action == "stop"
            cmd << "--time" << value_text("stop_time")
          end
          if PodmanContainer.py_truthy?(@params["restart_time"]?) && @action == "restart"
            cmd << "--time" << value_text("restart_time")
          end
          if PodmanContainer.py_truthy?(@params["delete_depend"]?) && @action == "delete"
            cmd << "--depend"
          end
          if PodmanContainer.py_truthy?(@params["delete_time"]?) && @action == "delete"
            cmd << "--time" << value_text("delete_time")
          end
          if PodmanContainer.py_truthy?(@params["delete_volumes"]?) && @action == "delete"
            cmd << "--volumes"
          end
          if PodmanContainer.py_truthy?(@params["force_delete"]?) && @action == "delete"
            cmd << "--force"
          end
          cmd << value_text("name")
          cmd
        end

        private def value(key : String) : JSON::Any
          @params[key]? || PodmanContainer.none
        end

        private def value_text(key : String) : String
          PodmanContainer.python_str(value(key))
        end

        private def truthy?(key : String) : Bool
          PodmanContainer.py_truthy?(value(key))
        end

        private def list_of(key : String) : Array(JSON::Any)
          value(key).as_a? || [] of JSON::Any
        end

        private def hash_of(key : String) : Hash(String, JSON::Any)
          value(key).as_h? || {} of String => JSON::Any
        end

        private def check_version(param : String, minv : String) : Nil
          if PodmanContainer.loose_version_compare(minv, @version) > 0
            fail!("Parameter #{param} is supported from podman version #{minv} only! Current version is #{@version}")
          end
        end

        private def fail!(message : String) : Nil
          if f = @fail
            f.call(message)
          end
          raise message
        end

        private def add_pair(cmd : Array(String), flag : String, key : String) : Nil
          cmd << flag << value_text(key)
        end

        private def add_eq(cmd : Array(String), flag : String, key : String) : Nil
          cmd << "#{flag}=#{value_text(key)}"
        end

        private def add_list_pair(cmd : Array(String), flag : String, key : String) : Nil
          list_of(key).each { |item| cmd << flag << PodmanContainer.python_str(item) }
        end

        private def add_list_pair_skip_empty(cmd : Array(String), flag : String, key : String) : Nil
          list_of(key).each do |item|
            text = PodmanContainer.python_str(item)
            next if text.empty?
            cmd << flag << text
          end
        end

        private def add_list_eq(cmd : Array(String), flag : String, key : String) : Nil
          list_of(key).each { |item| cmd << "#{flag}=#{PodmanContainer.python_str(item)}" }
        end

        private def add_dict_pair_colon(cmd : Array(String), flag : String, key : String) : Nil
          hash_of(key).each { |k, v| cmd << flag << "#{k}:#{PodmanContainer.python_str(v)}" }
        end

        private def add_dict_pair_equal(cmd : Array(String), flag : String, key : String) : Nil
          hash_of(key).each { |k, v| cmd << flag << "#{k}=#{PodmanContainer.python_str(v)}" }
        end

        private def add_dict_eq(cmd : Array(String), flag : String, key : String) : Nil
          hash_of(key).each { |k, v| cmd << "#{flag}=#{k}=#{PodmanContainer.python_str(v)}" }
        end

        # Python's str.join() over a dict item tuple rejects a non-str
        # member with "sequence item 1: expected str instance, X found";
        # addparam methods that do not to_bytes/str() their values (or
        # annotation/blkio_weight_device/etc_hosts/tmpfs) crash there.
        private def add_strict_dict_pair(cmd : Array(String), flag : String, key : String, sep : String) : Nil
          hash_of(key).each do |k, v|
            text = v.as_s?
            unless text
              raise BuildCrash.new("sequence item 1: expected str instance, #{crash_type_name(v)} found")
            end
            cmd << flag << "#{k}#{sep}#{text}"
          end
        end

        private def crash_type_name(value : JSON::Any) : String
          case value.raw
          when Nil          then "NoneType"
          when Bool         then "bool"
          when Int64, Int32 then "int"
          when Float64      then "float"
          when Array        then "list"
          when Hash         then "dict"
          else                   "str"
          end
        end

        private def add_bool_eq(cmd : Array(String), flag : String, key : String) : Nil
          cmd << "#{flag}=#{value_text(key)}"
        end

        private def add_bool_flag(cmd : Array(String), flag : String, key : String) : Nil
          cmd << flag if truthy?(key)
        end

        private def add_joined(cmd : Array(String), flag : String, key : String) : Nil
          joined = list_of(key).map { |item| PodmanContainer.python_str(item) }.join(",")
          cmd << flag << joined
        end

        # One PodmanModuleParams.addparam_* method, keyed by its module
        # parameter name (the source's dispatch: params order, not argspec
        # order, decides the argv order).
        private def addparam(param : String, cmd : Array(String)) : Nil # ameba:disable Metrics/CyclomaticComplexity
          case param
          when "annotation"
            add_strict_dict_pair(cmd, "--annotation", "annotation", "=")
          when "arch"
            add_eq(cmd, "--arch", "arch")
          when "attach"
            add_list_eq(cmd, "--attach", "attach")
          when "authfile"
            add_pair(cmd, "--authfile", "authfile")
          when "blkio_weight"
            add_pair(cmd, "--blkio-weight", "blkio_weight")
          when "blkio_weight_device"
            add_strict_dict_pair(cmd, "--blkio-weight-device", "blkio_weight_device", ":")
          when "cap_add"
            add_list_pair(cmd, "--cap-add", "cap_add")
          when "cap_drop"
            add_list_pair(cmd, "--cap-drop", "cap_drop")
          when "cgroups"
            check_version("--cgroups", "1.6.0")
            add_eq(cmd, "--cgroups", "cgroups")
          when "cgroupns"
            check_version("--cgroupns", "1.6.2")
            add_eq(cmd, "--cgroupns", "cgroupns")
          when "cgroup_parent"
            add_pair(cmd, "--cgroup-parent", "cgroup_parent")
          when "cgroup_conf"
            hash_of("cgroup_conf").each do |k, v|
              cmd << "--cgroup-conf=#{k}=#{PodmanContainer.python_str(v)}"
            end
          when "chrootdirs"
            add_pair(cmd, "--chrootdirs", "chrootdirs")
          when "cidfile"
            add_pair(cmd, "--cidfile", "cidfile")
          when "conmon_pidfile"
            add_pair(cmd, "--conmon-pidfile", "conmon_pidfile")
          when "cpu_period"
            add_pair(cmd, "--cpu-period", "cpu_period")
          when "cpu_quota"
            add_pair(cmd, "--cpu-quota", "cpu_quota")
          when "cpu_rt_period"
            add_pair(cmd, "--cpu-rt-period", "cpu_rt_period")
          when "cpu_rt_runtime"
            add_pair(cmd, "--cpu-rt-runtime", "cpu_rt_runtime")
          when "cpu_shares"
            add_pair(cmd, "--cpu-shares", "cpu_shares")
          when "cpus"
            add_pair(cmd, "--cpus", "cpus")
          when "cpuset_cpus"
            add_pair(cmd, "--cpuset-cpus", "cpuset_cpus")
          when "cpuset_mems"
            add_pair(cmd, "--cpuset-mems", "cpuset_mems")
          when "decryption_key"
            add_eq(cmd, "--decryption-key", "decryption_key")
          when "detach"
            if @action != "create" && !truthy?("attach")
              cmd << "--detach=#{value_text("detach")}"
            end
          when "detach_keys"
            add_pair(cmd, "--detach-keys", "detach_keys")
          when "device"
            add_list_pair(cmd, "--device", "device")
          when "device_cgroup_rule"
            add_eq(cmd, "--device-cgroup-rule", "device_cgroup_rule")
          when "device_read_bps"
            add_list_pair(cmd, "--device-read-bps", "device_read_bps")
          when "device_read_iops"
            add_list_pair(cmd, "--device-read-iops", "device_read_iops")
          when "device_write_bps"
            add_list_pair(cmd, "--device-write-bps", "device_write_bps")
          when "device_write_iops"
            add_list_pair(cmd, "--device-write-iops", "device_write_iops")
          when "dns"
            add_joined(cmd, "--dns", "dns")
          when "dns_option"
            add_pair(cmd, "--dns-option", "dns_option")
          when "dns_search"
            add_list_pair(cmd, "--dns-search", "dns_search")
          when "entrypoint"
            add_eq(cmd, "--entrypoint", "entrypoint")
          when "env"
            add_dict_pair_equal(cmd, "--env", "env")
          when "env_file"
            add_list_pair(cmd, "--env-file", "env_file")
          when "env_host"
            check_version("--env-host", "1.5.0")
            add_eq(cmd, "--env-host", "env_host")
          when "etc_hosts"
            add_strict_dict_pair(cmd, "--add-host", "etc_hosts", ":")
          when "env_merge"
            add_dict_pair_equal(cmd, "--env-merge", "env_merge")
          when "expose"
            add_list_pair(cmd, "--expose", "expose")
          when "gidmap"
            add_list_pair(cmd, "--gidmap", "gidmap")
          when "gpus"
            add_pair(cmd, "--gpus", "gpus")
          when "group_add"
            add_list_pair(cmd, "--group-add", "group_add")
          when "group_entry"
            add_pair(cmd, "--group-entry", "group_entry")
          when "healthcheck"
            add_pair(cmd, "--healthcheck-command", "healthcheck")
          when "healthcheck_interval"
            add_pair(cmd, "--healthcheck-interval", "healthcheck_interval")
          when "healthcheck_retries"
            add_pair(cmd, "--healthcheck-retries", "healthcheck_retries")
          when "healthcheck_start_period"
            add_pair(cmd, "--healthcheck-start-period", "healthcheck_start_period")
          when "health_startup_cmd"
            add_pair(cmd, "--health-startup-cmd", "health_startup_cmd")
          when "health_startup_interval"
            add_pair(cmd, "--health-startup-interval", "health_startup_interval")
          when "healthcheck_timeout"
            add_pair(cmd, "--healthcheck-timeout", "healthcheck_timeout")
          when "health_startup_retries"
            add_pair(cmd, "--health-startup-retries", "health_startup_retries")
          when "health_startup_success"
            add_pair(cmd, "--health-startup-success", "health_startup_success")
          when "health_startup_timeout"
            add_pair(cmd, "--health-startup-timeout", "health_startup_timeout")
          when "healthcheck_failure_action"
            add_pair(cmd, "--health-on-failure", "healthcheck_failure_action")
          when "hooks_dir"
            add_list_eq(cmd, "--hooks-dir", "hooks_dir")
          when "hostname"
            add_pair(cmd, "--hostname", "hostname")
          when "hostuser"
            add_pair(cmd, "--hostuser", "hostuser")
          when "http_proxy"
            add_eq(cmd, "--http-proxy", "http_proxy")
          when "image_volume"
            add_pair(cmd, "--image-volume", "image_volume")
          when "init"
            add_bool_flag(cmd, "--init", "init")
          when "init_path"
            add_pair(cmd, "--init-path", "init_path")
          when "init_ctr"
            add_pair(cmd, "--init-ctr", "init_ctr")
          when "interactive"
            add_eq(cmd, "--interactive", "interactive")
          when "ip"
            add_pair(cmd, "--ip", "ip")
          when "ip6"
            add_pair(cmd, "--ip6", "ip6")
          when "ipc"
            add_pair(cmd, "--ipc", "ipc")
          when "kernel_memory"
            add_pair(cmd, "--kernel-memory", "kernel_memory")
          when "label"
            add_dict_pair_equal(cmd, "--label", "label")
          when "label_file"
            add_pair(cmd, "--label-file", "label_file")
          when "log_driver"
            add_pair(cmd, "--log-driver", "log_driver")
          when "log_opt"
            hash_of("log_opt").each do |k, v|
              next if v.raw.nil?
              cmd << "--log-opt" << "#{k.gsub("max_size", "max-size")}=#{PodmanContainer.python_str(v)}"
            end
          when "log_level"
            add_pair(cmd, "--log-level", "log_level")
          when "mac_address"
            add_pair(cmd, "--mac-address", "mac_address")
          when "memory"
            add_pair(cmd, "--memory", "memory")
          when "memory_reservation"
            add_pair(cmd, "--memory-reservation", "memory_reservation")
          when "memory_swap"
            add_pair(cmd, "--memory-swap", "memory_swap")
          when "memory_swappiness"
            add_pair(cmd, "--memory-swappiness", "memory_swappiness")
          when "mount"
            add_list_pair_skip_empty(cmd, "--mount", "mount")
          when "network"
            nets = list_of("network").map { |item| PodmanContainer.python_str(item) }
            if PodmanContainer.loose_version_compare(@version, "4.0.0") >= 0
              nets.each { |net| cmd << "--network" << net }
            else
              cmd << "--network" << nets.join(",")
            end
          when "network_aliases"
            add_list_pair(cmd, "--network-alias", "network_aliases")
          when "no_hosts"
            add_eq(cmd, "--no-hosts", "no_hosts")
          when "no_healthcheck"
            add_bool_flag(cmd, "--no-healthcheck", "no_healthcheck")
          when "oom_kill_disable"
            add_eq(cmd, "--oom-kill-disable", "oom_kill_disable")
          when "oom_score_adj"
            add_pair(cmd, "--oom-score-adj", "oom_score_adj")
          when "os"
            add_pair(cmd, "--os", "os")
          when "passwd"
            add_bool_flag(cmd, "--passwd", "passwd")
          when "passwd_entry"
            add_pair(cmd, "--passwd-entry", "passwd_entry")
          when "personality"
            add_pair(cmd, "--personality", "personality")
          when "pid"
            add_pair(cmd, "--pid", "pid")
          when "pid_file"
            add_pair(cmd, "--pid-file", "pid_file")
          when "pids_limit"
            add_pair(cmd, "--pids-limit", "pids_limit")
          when "platform"
            add_pair(cmd, "--platform", "platform")
          when "pod"
            add_pair(cmd, "--pod", "pod")
          when "pod_id_file"
            add_pair(cmd, "--pod-id-file", "pod_id_file")
          when "preserve_fd"
            add_list_pair(cmd, "--preserve-fd", "preserve_fd")
          when "preserve_fds"
            add_pair(cmd, "--preserve-fds", "preserve_fds")
          when "privileged"
            add_eq(cmd, "--privileged", "privileged")
          when "publish"
            add_list_pair(cmd, "--publish", "publish")
          when "publish_all"
            add_eq(cmd, "--publish-all", "publish_all")
          when "pull"
            add_eq(cmd, "--pull", "pull")
          when "rdt_class"
            add_pair(cmd, "--rdt-class", "rdt_class")
          when "read_only"
            add_eq(cmd, "--read-only", "read_only")
          when "read_only_tmpfs"
            add_eq(cmd, "--read-only-tmpfs", "read_only_tmpfs")
          when "requires"
            add_joined(cmd, "--requires", "requires")
          when "restart_policy"
            add_eq(cmd, "--restart", "restart_policy")
          when "retry"
            add_pair(cmd, "--retry", "retry")
          when "retry_delay"
            add_pair(cmd, "--retry-delay", "retry_delay")
          when "rm"
            add_bool_flag(cmd, "--rm", "rm")
          when "rmi"
            add_bool_flag(cmd, "--rmi", "rmi")
          when "rootfs"
            add_eq(cmd, "--rootfs", "rootfs")
          when "sdnotify"
            add_eq(cmd, "--sdnotify", "sdnotify")
          when "seccomp_policy"
            add_pair(cmd, "--seccomp-policy", "seccomp_policy")
          when "secrets"
            add_list_pair(cmd, "--secret", "secrets")
          when "security_opt"
            add_list_pair(cmd, "--security-opt", "security_opt")
          when "shm_size"
            add_pair(cmd, "--shm-size", "shm_size")
          when "shm_size_systemd"
            add_pair(cmd, "--shm-size-systemd", "shm_size_systemd")
          when "sig_proxy"
            add_eq(cmd, "--sig-proxy", "sig_proxy")
          when "stop_signal"
            add_pair(cmd, "--stop-signal", "stop_signal")
          when "stop_timeout"
            add_pair(cmd, "--stop-timeout", "stop_timeout")
          when "subgidname"
            add_pair(cmd, "--subgidname", "subgidname")
          when "subuidname"
            add_pair(cmd, "--subuidname", "subuidname")
          when "sysctl"
            add_dict_pair_equal(cmd, "--sysctl", "sysctl")
          when "systemd"
            cmd << "--systemd=#{value_text("systemd").downcase}"
          when "timeout"
            add_pair(cmd, "--timeout", "timeout")
          when "timezone"
            add_eq(cmd, "--tz", "timezone")
          when "tls_verify"
            add_eq(cmd, "--tls-verify", "tls_verify")
          when "tmpfs"
            add_strict_dict_pair(cmd, "--tmpfs", "tmpfs", ":")
          when "tty"
            add_eq(cmd, "--tty", "tty")
          when "uidmap"
            add_list_pair(cmd, "--uidmap", "uidmap")
          when "ulimit"
            add_list_pair(cmd, "--ulimit", "ulimit")
          when "umask"
            add_pair(cmd, "--umask", "umask")
          when "unsetenv"
            add_list_pair(cmd, "--unsetenv", "unsetenv")
          when "unsetenv_all"
            add_bool_flag(cmd, "--unsetenv-all", "unsetenv_all")
          when "user"
            add_pair(cmd, "--user", "user")
          when "userns"
            add_pair(cmd, "--userns", "userns")
          when "uts"
            add_pair(cmd, "--uts", "uts")
          when "variant"
            add_pair(cmd, "--variant", "variant")
          when "volume"
            add_list_pair_skip_empty(cmd, "--volume", "volume")
          when "volumes_from"
            add_list_pair(cmd, "--volumes-from", "volumes_from")
          when "workdir"
            add_pair(cmd, "--workdir", "workdir")
          when "cmd_args"
            list_of("cmd_args").each { |item| cmd << PodmanContainer.python_str(item) }
          end
        end
      end

      # PodmanContainerDiff: compares a task's module parameters against a
      # container inspect (lower_keys'd) and its image inspect. `different`
      # mirrors is_different(): with --diff off it stops at the first
      # differing parameter, with --diff on it records every differing
      # parameter's before/after operands.
      class Diff
        GENERIC = {
          "arch"                     => {"--arch", false},
          "authfile"                 => {"--authfile", false},
          "blkio_weight"             => {"--blkio-weight", false},
          "blkio_weight_device"      => {"--blkio-weight-device", false},
          "cgroup_conf"              => {"--cgroup-conf", false},
          "cgroup_parent"            => {"--cgroup-parent", false},
          "cgroupns"                 => {"--cgroupns", false},
          "chrootdirs"               => {"--chrootdirs", false},
          "conmon_pidfile"           => {"--conmon-pidfile", false},
          "cpu_period"               => {"--cpu-period", false},
          "cpu_quota"                => {"--cpu-quota", false},
          "cpu_rt_period"            => {"--cpu-rt-period", false},
          "cpu_rt_runtime"           => {"--cpu-rt-runtime", false},
          "cpu_shares"               => {"--cpu-shares", false},
          "cpus"                     => {"--cpus", false},
          "cpuset_cpus"              => {"--cpuset-cpus", false},
          "cpuset_mems"              => {"--cpuset-mems", false},
          "decryption_key"           => {"--decryption-key", false},
          "device"                   => {"--device", false},
          "device_cgroup_rule"       => {"--device-cgroup-rule", false},
          "device_read_bps"          => {"--device-read-bps", false},
          "device_read_iops"         => {"--device-read-iops", false},
          "device_write_bps"         => {"--device-write-bps", false},
          "device_write_iops"        => {"--device-write-iops", false},
          "dns"                      => {"--dns", false},
          "dns_option"               => {"--dns-option", false},
          "dns_search"               => {"--dns-search", false},
          "env"                      => {"--env", false},
          "env_file"                 => {"--env-file", false},
          "env_host"                 => {"--env-host", false},
          "env_merge"                => {"--env-merge", false},
          "expose"                   => {"--expose", false},
          "gidmap"                   => {"--gidmap", false},
          "gpus"                     => {"--gpus", false},
          "group_add"                => {"--group-add", false},
          "group_entry"              => {"--group-entry", false},
          "health_startup_cmd"       => {"--health-startup-cmd", false},
          "health_startup_interval"  => {"--health-startup-interval", false},
          "health_startup_retries"   => {"--health-startup-retries", false},
          "health_startup_success"   => {"--health-startup-success", false},
          "health_startup_timeout"   => {"--health-startup-timeout", false},
          "healthcheck_interval"     => {"--healthcheck-interval", false},
          "healthcheck_retries"      => {"--healthcheck-retries", false},
          "healthcheck_start_period" => {"--healthcheck-start-period", false},
          "healthcheck_timeout"      => {"--healthcheck-timeout", false},
          "hooks_dir"                => {"--hooks-dir", false},
          "hostname"                 => {"--hostname", false},
          "hostuser"                 => {"--hostuser", false},
          "http_proxy"               => {"--http-proxy", false},
          "image_volume"             => {"--image-volume", false},
          "init"                     => {"--init", true},
          "init_ctr"                 => {"--init-ctr", false},
          "init_path"                => {"--init-path", false},
          "interactive"              => {"--interactive", false},
          "ip"                       => {"--ip", false},
          "ip6"                      => {"--ip6", false},
          "ipc"                      => {"--ipc", false},
          "label_file"               => {"--label-file", false},
          "log_driver"               => {"--log-driver", false},
          "log_opt"                  => {"--log-opt", false},
          "mac_address"              => {"--mac-address", false},
          "memory"                   => {"--memory", false},
          "memory_reservation"       => {"--memory-reservation", false},
          "memory_swap"              => {"--memory-swap", false},
          "memory_swappiness"        => {"--memory-swappiness", false},
          "mount"                    => {"--mount", false},
          "network"                  => {"--network", false},
          "network_aliases"          => {"--network-alias", false},
          "no_healthcheck"           => {"--no-healthcheck", true},
          "no_hosts"                 => {"--no-hosts", false},
          "oom_kill_disable"         => {"--oom-kill-disable", false},
          "oom_score_adj"            => {"--oom-score-adj", false},
          "os"                       => {"--os", false},
          "passwd"                   => {"--passwd", true},
          "passwd_entry"             => {"--passwd-entry", false},
          "personality"              => {"--personality", false},
          "pid"                      => {"--pid", false},
          "pid_file"                 => {"--pid-file", false},
          "pids_limit"               => {"--pids-limit", false},
          "platform"                 => {"--platform", false},
          "privileged"               => {"--privileged", false},
          "publish"                  => {"--publish", false},
          "publish_all"              => {"--publish-all", false},
          "pull"                     => {"--pull", false},
          "rdt_class"                => {"--rdt-class", false},
          "read_only"                => {"--read-only", false},
          "read_only_tmpfs"          => {"--read-only-tmpfs", false},
          "requires"                 => {"--requires", false},
          "restart_policy"           => {"--restart", false},
          "retry"                    => {"--retry", false},
          "retry_delay"              => {"--retry-delay", false},
          "rmi"                      => {"--rmi", true},
          "rootfs"                   => {"--rootfs", false},
          "seccomp_policy"           => {"--seccomp-policy", false},
          "secrets"                  => {"--secret", false},
          "security_opt"             => {"--security-opt", false},
          "shm_size"                 => {"--shm-size", false},
          "shm_size_systemd"         => {"--shm-size-systemd", false},
          "stop_signal"              => {"--stop-signal", false},
          "stop_timeout"             => {"--stop-timeout", false},
          "subgidname"               => {"--subgidname", false},
          "subuidname"               => {"--subuidname", false},
          "sysctl"                   => {"--sysctl", false},
          "timeout"                  => {"--timeout", false},
          "timezone"                 => {"--tz", false},
          "tls_verify"               => {"--tls-verify", false},
          "uidmap"                   => {"--uidmap", false},
          "ulimit"                   => {"--ulimit", false},
          "umask"                    => {"--umask", false},
          "unsetenv"                 => {"--unsetenv", false},
          "unsetenv_all"             => {"--unsetenv-all", true},
          "user"                     => {"--user", false},
          "userns"                   => {"--userns", false},
          "uts"                      => {"--uts", false},
          "variant"                  => {"--variant", false},
          "volumes_from"             => {"--volumes-from", false},
          "workdir"                  => {"--workdir", false},
        }

        # Python's dir(self) sorts the method names lexicographically, and
        # is_different walks them in that order.
        ORDER = [
          "annotation", "arch", "authfile", "blkio_weight", "blkio_weight_device",
          "cap_add", "cap_drop", "cgroup_conf", "cgroup_parent", "cgroupns",
          "chrootdirs", "command", "conmon_pidfile", "cpu_period", "cpu_quota",
          "cpu_rt_period", "cpu_rt_runtime", "cpu_shares", "cpus", "cpuset_cpus",
          "cpuset_mems", "decryption_key", "device", "device_cgroup_rule",
          "device_read_bps", "device_read_iops", "device_write_bps",
          "device_write_iops", "dns", "dns_option", "dns_search", "env",
          "env_file", "env_host", "env_merge", "etc_hosts", "expose", "gidmap",
          "gpus", "group_add", "group_entry", "health_startup_cmd",
          "health_startup_interval", "health_startup_retries",
          "health_startup_success", "health_startup_timeout", "healthcheck",
          "healthcheck_failure_action", "healthcheck_interval",
          "healthcheck_retries", "healthcheck_start_period", "healthcheck_timeout",
          "hooks_dir", "hostname", "hostuser", "http_proxy", "image",
          "image_volume", "init", "init_ctr", "init_path", "interactive", "ip",
          "ip6", "ipc", "label", "label_file", "log_driver", "log_opt",
          "mac_address", "memory", "memory_reservation", "memory_swap",
          "memory_swappiness", "mount", "network", "network_aliases",
          "no_healthcheck", "no_hosts", "oom_kill_disable", "oom_score_adj", "os",
          "passwd", "passwd_entry", "personality", "pid", "pid_file",
          "pids_limit", "platform", "privileged", "publish", "publish_all",
          "pull", "rdt_class", "read_only", "read_only_tmpfs", "requires",
          "restart_policy", "retry", "retry_delay", "rm", "rmi", "rootfs",
          "seccomp_policy", "secrets", "security_opt", "shm_size",
          "shm_size_systemd", "stop_signal", "stop_timeout", "subgidname",
          "subuidname", "sysctl", "systemd", "timeout", "timezone", "tls_verify",
          "tmpfs", "tty", "uidmap", "ulimit", "umask", "unsetenv",
          "unsetenv_all", "user", "userns", "uts", "variant", "volume",
          "volumes_from", "workdir",
        ]

        getter before : Hash(String, JSON::Any)
        getter after : Hash(String, JSON::Any)

        @params : Hash(String, JSON::Any)
        @info : Hash(String, JSON::Any)
        @image_info : Hash(String, JSON::Any)
        @config : Hash(String, JSON::Any)
        @hostconfig : Hash(String, JSON::Any)

        def initialize(@module_params : Hash(String, JSON::Any), info : JSON::Any,
                       image_info : JSON::Any, @version : String, @diff_mode : Bool)
          @info = PodmanContainer.lower_keys(info).as_h? || {} of String => JSON::Any
          @image_info = PodmanContainer.lower_keys(image_info).as_h? || {} of String => JSON::Any
          @params = defaultize(@module_params)
          @config = @info["config"]?.try(&.as_h?) || {} of String => JSON::Any
          @hostconfig = @info["hostconfig"]?.try(&.as_h?) || {} of String => JSON::Any
          @before = {} of String => JSON::Any
          @after = {} of String => JSON::Any
        end

        def defaultize(module_params : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
          defaults = {"detach"    => JSON::Any.new(true),
                      "log_level" => JSON::Any.new("error"),
                      "tty"       => JSON::Any.new(false)}
          if PodmanContainer.loose_version_compare(@version, "1.8.0") >= 0 &&
             PodmanContainer.loose_version_compare(@version, "1.9.0") < 0
            defaults["cpu_shares"] = JSON::Any.new(1024_i64)
          end
          if PodmanContainer.loose_version_compare(@version, "3.0.0") >= 0
            defaults["log_level"] = JSON::Any.new("warning")
          end
          result = {} of String => JSON::Any
          module_params.each do |key, value|
            if value.raw.nil? && defaults.has_key?(key)
              result[key] = defaults[key]
            else
              result[key] = value
            end
          end
          result
        end

        def different : Bool
          fail_fast = !@diff_mode
          different = false
          ORDER.each do |name|
            if diff_one(name)
              return true if fail_fast
              different = true
            end
          end
          different
        end

        def diff_json : JSON::Any
          JSON::Any.new({"before" => JSON::Any.new(@before), "after" => JSON::Any.new(@after)})
        end

        private def update_and_compare(param_name : String, before : JSON::Any?, after : JSON::Any?) : Bool
          unless PodmanContainer.json_equal?(before, after)
            @before[param_name] = before || PodmanContainer.none
            @after[param_name] = after || PodmanContainer.none
            return true
          end
          false
        end

        private def diff_generic_param(module_arg : String, cmd_arg : String, boolean_type : Bool = false) : Bool
          before, after = PodmanContainer.diff_generic(@params, @config, module_arg, cmd_arg, boolean_type)
          update_and_compare(module_arg, before, after)
        end

        private def param(key : String) : JSON::Any?
          @params[key]?
        end

        private def diff_one(name : String) : Bool # ameba:disable Metrics/CyclomaticComplexity
          case name
          when "annotation"                 then diff_annotation
          when "cap_add"                    then diff_cap_add
          when "cap_drop"                   then diff_cap_drop
          when "command"                    then diff_command
          when "etc_hosts"                  then diff_etc_hosts
          when "healthcheck"                then diff_healthcheck
          when "healthcheck_failure_action" then diff_healthcheck_failure_action
          when "image"                      then diff_image
          when "label"                      then diff_label
          when "rm"                         then diff_rm
          when "systemd"                    then diff_systemd
          when "tmpfs"                      then diff_tmpfs
          when "tty"                        then diff_tty
          when "volume"                     then diff_volume
          else
            if spec = GENERIC[name]?
              diff_generic_param(name, spec[0], spec[1])
            else
              false
            end
          end
        end

        private def diff_annotation : Bool
          before_h = (@config["annotations"]?.try(&.as_h?) || {} of String => JSON::Any)
          after_h = before_h.dup
          if ann = param("annotation")
            if ah = ann.as_h?
              ah.each { |k, v| after_h[k] = v }
            end
          end
          update_and_compare("annotation", JSON::Any.new(before_h), JSON::Any.new(after_h))
        end

        private def diff_cap_add : Bool
          before_vals = (@info["effectivecaps"]?.try(&.as_a?) || [] of JSON::Any).map do |item|
            PodmanContainer.python_str(item).downcase
          end
          after_vals = [] of String
          if cap_add = param("cap_add")
            if arr = cap_add.as_a?
              arr.each do |cap|
                text = PodmanContainer.python_str(cap).downcase
                text = "cap_#{text}" unless text.starts_with?("cap_")
                after_vals << text
              end
            end
          end
          after_vals.concat(before_vals)
          sorted_before = before_vals.uniq.sort!
          sorted_after = after_vals.uniq.sort!
          update_and_compare("cap_add", json_strings(sorted_before), json_strings(sorted_after))
        end

        private def diff_cap_drop : Bool
          before_vals = (@info["effectivecaps"]?.try(&.as_a?) || [] of JSON::Any).map do |item|
            PodmanContainer.python_str(item).downcase
          end
          after_vals = before_vals.dup
          if cap_drop = param("cap_drop")
            if arr = cap_drop.as_a?
              arr.each do |cap|
                text = PodmanContainer.python_str(cap).downcase
                text = "cap_#{text}" unless text.starts_with?("cap_")
                if idx = after_vals.index(text)
                  after_vals.delete_at(idx)
                end
              end
            end
          end
          update_and_compare("cap_drop", json_strings(before_vals.uniq.sort!), json_strings(after_vals.uniq.sort!))
        end

        # diffparam_command's _join_quotes helper.
        private def join_quotes(com_list : Array(JSON::Any)) : Array(String)
          result = [] of String
          buffer = [] of String
          in_quotes = false
          com_list.each do |item_any|
            item = PodmanContainer.python_str(item_any)
            if item.starts_with?('"') && !in_quotes
              buffer << item
              in_quotes = true
            elsif item.ends_with?('"') && in_quotes
              buffer << item
              result << buffer.join(" ").lstrip('"').rstrip('"')
              buffer = [] of String
              in_quotes = false
            elsif in_quotes
              buffer << item
            else
              result << item
            end
          end
          result.concat(buffer) if in_quotes
          result
        end

        private def diff_command : Bool
          command_param = param("command")
          return false if command_param.nil? || command_param.raw.nil?
          before_any = @config["cmd"]?
          before : JSON::Any? = before_any
          if PodmanContainer.py_truthy?(before_any)
            if arr = before_any.try(&.as_a?)
              before = json_strings(join_quotes(arr))
            end
          end
          after : JSON::Any? = command_param
          if arr = command_param.as_a?
            after = json_strings(arr.map { |item| PodmanContainer.python_str(item) })
          elsif str = command_param.as_s?
            after = json_strings(Shell.shlex_split(str))
          end
          update_and_compare("command", before, after)
        end

        private def diff_etc_hosts : Bool
          before_h = {} of String => JSON::Any
          if extra = @hostconfig["extrahosts"]?.try(&.as_a?)
            extra.each do |item|
              text = PodmanContainer.python_str(item)
              key, sep, val = text.partition(":")
              before_h[key] = JSON::Any.new(val) unless sep.empty?
            end
          end
          after_any = param("etc_hosts")
          after_h = if PodmanContainer.py_truthy?(after_any)
                      after_any.try(&.as_h?) || {} of String => JSON::Any
                    else
                      {} of String => JSON::Any
                    end
          update_and_compare("etc_hosts", JSON::Any.new(before_h), JSON::Any.new(after_h))
        end

        private def diff_healthcheck : Bool
          before : JSON::Any = JSON::Any.new("")
          if @config.has_key?("healthcheck")
            hc = @config["healthcheck"]?.try(&.as_h?)
            test = hc.try(&.["test"]?).try(&.as_a?)
            if test && test.size > 1
              before = test[1]
            end
          end
          param_val = param("healthcheck")
          after = if param_val && PodmanContainer.py_truthy?(param_val)
                    param_val
                  else
                    before
                  end
          update_and_compare("healthcheck", before, after)
        end

        private def diff_healthcheck_failure_action : Bool
          before = if @config.has_key?("healthcheckonfailureaction")
                     @config["healthcheckonfailureaction"]? || PodmanContainer.none
                   else
                     JSON::Any.new("")
                   end
          param_val = param("healthcheck_failure_action")
          after = if param_val && PodmanContainer.py_truthy?(param_val)
                    param_val
                  else
                    before
                  end
          update_and_compare("healthcheckonfailureaction", before, after)
        end

        private def diff_image : Bool
          before_id = @info["image"]?
          before_id = @info["rootfs"]? unless PodmanContainer.py_truthy?(before_id)
          after_id = @image_info["id"]?
          if PodmanContainer.json_equal?(before_id, after_id)
            return update_and_compare("image", before_id, after_id)
          end
          rootfs_val = @info["rootfs"]?
          rootfs_nonempty = if rootfs_val.nil?
                              true
                            else
                              PodmanContainer.python_str(rootfs_val) != ""
                            end
          is_rootfs = rootfs_nonempty || PodmanContainer.py_truthy?(param("rootfs"))
          before = @config["image"]?
          before = before_id unless PodmanContainer.py_truthy?(before)
          after = param("image")
          mode = PodmanContainer.py_truthy?(param("image_strict")) || is_rootfs
          unless mode
            before_s = PodmanContainer.python_str(before).gsub(":latest", "")
            after_s = PodmanContainer.python_str(after).gsub(":latest", "")
            before = JSON::Any.new(before_s.split("/").last)
            after = JSON::Any.new(after_s.split("/").last)
          else
            return update_and_compare("image", before_id, after_id)
          end
          update_and_compare("image", before, after)
        end

        private def diff_label : Bool
          before_h = (@config["labels"]?.try(&.as_h?) || {} of String => JSON::Any).dup
          after_h = (@image_info["labels"]?.try(&.as_h?) || {} of String => JSON::Any).dup
          if label = param("label")
            if lh = label.as_h?
              lh.each do |k, v|
                after_h[PodmanContainer.python_str(k).downcase] = JSON::Any.new(PodmanContainer.python_str(v))
              end
            end
          end
          if before_h.has_key?("podman_systemd_unit")
            after_h.delete("podman_systemd_unit")
            before_h.delete("podman_systemd_unit")
          end
          update_and_compare("label", JSON::Any.new(before_h), JSON::Any.new(after_h))
        end

        private def diff_rm : Bool
          before = @hostconfig["autoremove"]?
          after = param("rm")
          if after.nil? || after.raw.nil?
            return update_and_compare("rm", JSON::Any.new(""), JSON::Any.new(""))
          end
          update_and_compare("rm", before, after)
        end

        private def diff_systemd : Bool
          if sys = param("systemd")
            unless sys.raw.nil?
              @params["systemd"] = JSON::Any.new(PodmanContainer.python_str(sys).downcase)
            end
          end
          diff_generic_param("systemd", "--systemd")
        end

        private def diff_tmpfs : Bool
          base = PodmanContainer.createcommand("--tmpfs", @config)
          before : JSON::Any? = base.empty? ? nil : JSON::Any.new(base)
          after : JSON::Any? = param("tmpfs")
          if before.nil? && (after.nil? || after.raw.nil?)
            return update_and_compare("tmpfs", before, after)
          end
          if after && !after.raw.nil?
            if ah = after.as_h?
              after = JSON::Any.new(
                ah.compact_map { |k, v| v.raw.nil? ? nil : "#{PodmanContainer.python_str(JSON::Any.new(k)).downcase}:#{PodmanContainer.python_str(v).downcase}" }.sort!.join(","))
            end
            if before && (bv = before.try(&.as_a?))
              before = if !bv.empty?
                         JSON::Any.new(bv.map { |item| PodmanContainer.python_str(item).downcase }.sort!.join(","))
                       else
                         JSON::Any.new("")
                       end
            else
              before = JSON::Any.new("")
            end
          end
          update_and_compare("tmpfs", before, after)
        end

        private def clean_volume(value : String) : String
          return "/" if value.rstrip("/").empty?
          value.gsub("//", "/").rstrip("/")
        end

        private def diff_volume : Bool # ameba:disable Metrics/CyclomaticComplexity
          base = PodmanContainer.createcommand("--volume", @config)
          before : JSON::Any? = base.empty? ? nil : JSON::Any.new(base)
          after : JSON::Any? = param("volume")
          if after && !after.raw.nil?
            if arr = after.as_a?
              after = json_strings(arr.map do |v|
                PodmanContainer.python_str(v).split(":")[0, 3].map { |part| clean_volume(part) }.join(":")
              end)
            end
          end
          if before && !before.raw.nil?
            if arr = before.as_a?
              before = json_strings(arr.map do |v|
                PodmanContainer.python_str(v).split(":")[0, 3].map { |part| clean_volume(part) }.join(":")
              end)
            end
          end
          if before.nil? && (after.nil? || after.raw.nil?)
            return update_and_compare("volume", before, after)
          end
          if after && !after.raw.nil?
            if arr = after.as_a?
              after = JSON::Any.new(arr.map { |item| PodmanContainer.python_str(item).downcase }.sort!.join(","))
            end
            if before && PodmanContainer.py_truthy?(before)
              if arr = before.as_a?
                before = JSON::Any.new(arr.map { |item| PodmanContainer.python_str(item).downcase }.sort!.join(","))
              end
            end
          end
          update_and_compare("volume", before, after)
        end

        private def diff_tty : Bool
          update_and_compare("tty", @config["tty"]?, param("tty"))
        end

        private def json_strings(values : Array(String)) : JSON::Any
          JSON::Any.new(values.map { |value| JSON::Any.new(value) })
        end
      end

      # quadlet.py ContainerQuadlet: its parameter name -> quadlet key map
      # (used in this declaration order for the [Container] lines) and the
      # custom_prepare_params() rewrites whose values feed those lines.
      class QuadletBuilder
        @p : Hash(String, JSON::Any)

        PARAM_MAP = [
          {"cap_add", "AddCapability"},
          {"device", "AddDevice"},
          {"annotation", "Annotation"},
          {"name", "ContainerName"},
          {"AutoUpdate", "AutoUpdate"},
          {"ContainersConfModule", "ContainersConfModule"},
          {"dns", "DNS"},
          {"dns_option", "DNSOption"},
          {"dns_search", "DNSSearch"},
          {"cap_drop", "DropCapability"},
          {"cgroups", "CgroupsMode"},
          {"entrypoint", "Entrypoint"},
          {"env", "Environment"},
          {"env_file", "EnvironmentFile"},
          {"env_host", "EnvironmentHost"},
          {"etc_hosts", "AddHost"},
          {"command", "Exec"},
          {"expose", "ExposeHostPort"},
          {"gidmap", "GIDMap"},
          {"global_args", "GlobalArgs"},
          {"group", "Group"},
          {"group_add", "GroupAdd"},
          {"healthcheck", "HealthCmd"},
          {"healthcheck_interval", "HealthInterval"},
          {"healthcheck_failure_action", "HealthOnFailure"},
          {"healthcheck_retries", "HealthRetries"},
          {"healthcheck_start_period", "HealthStartPeriod"},
          {"healthcheck_timeout", "HealthTimeout"},
          {"health_startup_cmd", "HealthStartupCmd"},
          {"health_startup_interval", "HealthStartupInterval"},
          {"health_startup_retries", "HealthStartupRetries"},
          {"health_startup_success", "HealthStartupSuccess"},
          {"health_startup_timeout", "HealthStartupTimeout"},
          {"hostname", "HostName"},
          {"image", "Image"},
          {"ip", "IP"},
          {"ip6", "IP6"},
          {"label", "Label"},
          {"log_driver", "LogDriver"},
          {"log_opt", "LogOpt"},
          {"Mask", "Mask"},
          {"mount", "Mount"},
          {"network", "Network"},
          {"network_aliases", "NetworkAlias"},
          {"no_new_privileges", "NoNewPrivileges"},
          {"sdnotify", "Notify"},
          {"pids_limit", "PidsLimit"},
          {"pod", "Pod"},
          {"publish", "PublishPort"},
          {"pull", "Pull"},
          {"read_only", "ReadOnly"},
          {"read_only_tmpfs", "ReadOnlyTmpfs"},
          {"rootfs", "Rootfs"},
          {"init", "RunInit"},
          {"SeccompProfile", "SeccompProfile"},
          {"secrets", "Secret"},
          {"SecurityLabelDisable", "SecurityLabelDisable"},
          {"SecurityLabelFileType", "SecurityLabelFileType"},
          {"SecurityLabelLevel", "SecurityLabelLevel"},
          {"SecurityLabelNested", "SecurityLabelNested"},
          {"SecurityLabelType", "SecurityLabelType"},
          {"shm_size", "ShmSize"},
          {"stop_signal", "StopSignal"},
          {"stop_timeout", "StopTimeout"},
          {"subgidname", "SubGIDMap"},
          {"subuidname", "SubUIDMap"},
          {"sysctl", "Sysctl"},
          {"timezone", "Timezone"},
          {"tmpfs", "Tmpfs"},
          {"uidmap", "UIDMap"},
          {"ulimit", "Ulimit"},
          {"Unmask", "Unmask"},
          {"user", "User"},
          {"userns", "UserNS"},
          {"volume", "Volume"},
          {"workdir", "WorkingDir"},
          {"podman_args", "PodmanArgs"},
        ]

        def initialize(@params : Hash(String, JSON::Any))
          parsed = JSON.parse(@params.to_json).as_h
          @p = parsed
        end

        def content : String
          prepare!
          lines = [] of String
          PARAM_MAP.each do |pair|
            key = pair[0]
            quadlet_key = pair[1]
            value = @p[key]?
            next if value.nil? || value.raw.nil?
            if arr = value.as_a?
              arr.each do |item|
                lines << "#{quadlet_key}=#{quadlet_value(item)}"
              end
            else
              lines << "#{quadlet_key}=#{quadlet_value(value)}"
            end
          end
          options = @p["quadlet_options"]?
          custom_text = if arr = options.try(&.as_a?)
                          if arr.empty?
                            ""
                          else
                            "\n" + arr.map { |item| PodmanContainer.python_str(item) }.join("\n")
                          end
                        else
                          ""
                        end
          "[Container]\n" + lines.join("\n") + custom_text + "\n"
        end

        private def quadlet_value(value : JSON::Any) : String
          bool = value.as_bool?
          unless bool.nil?
            return bool ? "true" : "false"
          end
          PodmanContainer.python_str(value)
        end

        private def key_present?(key : String) : Bool
          @p.has_key?(key) && !@p[key].raw.nil?
        end

        private def truthy?(key : String) : Bool
          PodmanContainer.py_truthy?(@p[key]?)
        end

        private def text(key : String) : String
          PodmanContainer.python_str(@p[key]?)
        end

        private def list(key : String) : Array(JSON::Any)
          @p[key]?.try(&.as_a?) || [] of JSON::Any
        end

        private def hash(key : String) : Hash(String, JSON::Any)
          @p[key]?.try(&.as_h?) || {} of String => JSON::Any
        end

        private def set(key : String, value : JSON::Any) : Nil
          @p[key] = value
        end

        private def set_strings(key : String, values : Array(String)) : Nil
          @p[key] = JSON::Any.new(values.map { |value| JSON::Any.new(value) })
        end

        private def append_arg(args : Array(JSON::Any), value : String) : Nil
          args << JSON::Any.new(value)
        end

        private def crash_type_name(value : JSON::Any) : String
          case value.raw
          when Nil          then "NoneType"
          when Bool         then "bool"
          when Int64, Int32 then "int"
          when Float64      then "float"
          when Array        then "list"
          when Hash         then "dict"
          else                   "str"
          end
        end

        private def prepare! : Nil # ameba:disable Metrics/CyclomaticComplexity
          if truthy?("annotation")
            set_strings("annotation", hash("annotation").map { |k, v| "#{k}=#{PodmanContainer.python_str(v)}" })
          end
          if truthy?("cap_add")
            set("cap_add", JSON::Any.new(list("cap_add").map { |item| PodmanContainer.python_str(item) }.join(" ")))
          end
          if truthy?("cap_drop")
            set("cap_drop", JSON::Any.new(list("cap_drop").map { |item| PodmanContainer.python_str(item) }.join(" ")))
          end
          if truthy?("command")
            if arr = @p["command"]?.try(&.as_a?)
              set("command", JSON::Any.new(arr.map { |item| PodmanContainer.python_str(item) }.join(" ")))
            end
          end
          if truthy?("label")
            set_strings("label", hash("label").map { |k, v| PodmanContainer.python_shlex_quote("#{k}=#{PodmanContainer.python_str(v)}") })
          end
          if truthy?("env")
            set_strings("env", hash("env").map { |k, v| PodmanContainer.python_shlex_quote("#{k}=#{PodmanContainer.python_str(v)}") })
          end
          if truthy?("rootfs")
            set("rootfs", @p["image"]? || PodmanContainer.none)
            set("image", PodmanContainer.none)
          end
          if truthy?("sysctl")
            set_strings("sysctl", hash("sysctl").map { |k, v| "#{k}=#{PodmanContainer.python_str(v)}" })
          end
          if truthy?("tmpfs")
            set_strings("tmpfs", hash("tmpfs").map do |k, v|
              PodmanContainer.py_truthy?(v) ? "#{k}:#{PodmanContainer.python_str(v)}" : k
            end)
          end

          set_strings("global_args", [] of String)
          if truthy?("user") && text("user").split(":").size > 1
            parts = text("user").split(":")
            if parts.size > 2
              raise BuildCrash.new("too many values to unpack (expected 2)")
            end
            if parts.size == 2
              set("user", JSON::Any.new(parts[0]))
              set("group", JSON::Any.new(parts[1]))
            end
          end
          if truthy?("security_opt")
            opts = list("security_opt")
            if idx = opts.index { |item| PodmanContainer.python_str(item) == "no-new-privileges" }
              set("no_new_privileges", JSON::Any.new(true))
              opts.delete_at(idx)
              set("security_opt", JSON::Any.new(opts))
            end
          end
          if truthy?("log_level")
            global_args_append("--log-level #{text("log_level")}")
          end
          if truthy?("debug")
            global_args_append("--log-level debug")
          end

          pargs = [] of JSON::Any
          if truthy?("arch")
            append_arg(pargs, "--arch #{text("arch")}")
          end
          if truthy?("authfile")
            append_arg(pargs, "--authfile #{text("authfile")}")
          end
          if truthy?("attach")
            list("attach").each { |item| append_arg(pargs, "--attach #{PodmanContainer.python_str(item)}") }
          end
          if truthy?("blkio_weight")
            append_arg(pargs, "--blkio-weight #{text("blkio_weight")}")
          end
          if truthy?("blkio_weight_device")
            append_arg(pargs, hash("blkio_weight_device").map do |k, v|
              article = v.as_s?
              unless article
                raise BuildCrash.new("sequence item 1: expected str instance, #{crash_type_name(v)} found")
              end
              "--blkio-weight-device #{k}:#{article}"
            end.join(" "))
          end
          if truthy?("cgroupns")
            append_arg(pargs, "--cgroupns #{text("cgroupns")}")
          end
          if truthy?("cgroup_conf")
            hash("cgroup_conf").each { |k, v| append_arg(pargs, "--cgroup-conf #{k}=#{PodmanContainer.python_str(v)}") }
          end
          if truthy?("cgroup_parent")
            append_arg(pargs, "--cgroup-parent #{text("cgroup_parent")}")
          end
          if truthy?("chrootdirs")
            append_arg(pargs, "--chrootdirs #{text("chrootdirs")}")
          end
          if truthy?("cidfile")
            append_arg(pargs, "--cidfile #{text("cidfile")}")
          end
          if truthy?("conmon_pidfile")
            append_arg(pargs, "--conmon-pidfile #{text("conmon_pidfile")}")
          end
          if truthy?("cpus")
            append_arg(pargs, "--cpus #{text("cpus")}")
          end
          if truthy?("cpuset_cpus")
            append_arg(pargs, "--cpuset-cpus #{text("cpuset_cpus")}")
          end
          if truthy?("cpuset_mems")
            append_arg(pargs, "--cpuset-mems #{text("cpuset_mems")}")
          end
          if truthy?("cpu_period")
            append_arg(pargs, "--cpu-period #{text("cpu_period")}")
          end
          if truthy?("cpu_quota")
            append_arg(pargs, "--cpu-quota #{text("cpu_quota")}")
          end
          if truthy?("cpu_rt_period")
            append_arg(pargs, "--cpu-rt-period #{text("cpu_rt_period")}")
          end
          if truthy?("cpu_rt_runtime")
            append_arg(pargs, "--cpu-rt-runtime #{text("cpu_rt_runtime")}")
          end
          if truthy?("cpu_shares")
            append_arg(pargs, "--cpu-shares #{text("cpu_shares")}")
          end
          if truthy?("decryption_key")
            append_arg(pargs, "--decryption-key #{text("decryption_key")}")
          end
          if truthy?("device_cgroup_rule")
            append_arg(pargs, "--device-cgroup-rule #{text("device_cgroup_rule")}")
          end
          if truthy?("device_read_bps")
            list("device_read_bps").each { |item| append_arg(pargs, "--device-read-bps #{PodmanContainer.python_str(item)}") }
          end
          if truthy?("device_read_iops")
            list("device_read_iops").each { |item| append_arg(pargs, "--device-read-iops #{PodmanContainer.python_str(item)}") }
          end
          if truthy?("device_write_bps")
            list("device_write_bps").each { |item| append_arg(pargs, "--device-write-bps #{PodmanContainer.python_str(item)}") }
          end
          if truthy?("device_write_iops")
            list("device_write_iops").each { |item| append_arg(pargs, "--device-write-iops #{PodmanContainer.python_str(item)}") }
          end
          if truthy?("etc_hosts")
            set_strings("etc_hosts", hash("etc_hosts").map { |k, v| "#{k}:#{PodmanContainer.python_str(v)}" })
          end
          if truthy?("env_merge")
            hash("env_merge").each { |k, v| append_arg(pargs, "--env #{k}=#{PodmanContainer.python_str(v)}") }
          end
          if truthy?("gpus")
            append_arg(pargs, "--gpus #{text("gpus")}")
          end
          if truthy?("group_entry")
            append_arg(pargs, "--group-entry #{text("group_entry")}")
          end
          if truthy?("hostuser")
            append_arg(pargs, "--hostuser #{text("hostuser")}")
          end
          if truthy?("hooks_dir")
            list("hooks_dir").each { |item| append_arg(pargs, "--hooks-dir #{PodmanContainer.python_str(item)}") }
          end
          if truthy?("http_proxy")
            append_arg(pargs, "--http-proxy #{text("http_proxy")}")
          end
          if truthy?("image_volume")
            append_arg(pargs, "--image-volume #{text("image_volume")}")
          end
          if truthy?("init_ctr")
            append_arg(pargs, "--init-ctr #{text("init_ctr")}")
          end
          if truthy?("init_path")
            append_arg(pargs, "--init-path #{text("init_path")}")
          end
          if truthy?("interactive")
            append_arg(pargs, "--interactive")
          end
          if truthy?("ipc")
            append_arg(pargs, "--ipc #{text("ipc")}")
          end
          if truthy?("kernel_memory")
            append_arg(pargs, "--kernel-memory #{text("kernel_memory")}")
          end
          if truthy?("label_file")
            append_arg(pargs, "--label-file #{text("label_file")}")
          end
          if truthy?("log_opt")
            set_strings("log_opt", hash("log_opt").compact_map do |k, v|
              v.raw.nil? ? nil : "#{k.gsub("max_size", "max-size")}=#{PodmanContainer.python_str(v)}"
            end)
          end
          if truthy?("mac_address")
            append_arg(pargs, "--mac-address #{text("mac_address")}")
          end
          if truthy?("memory")
            append_arg(pargs, "--memory #{text("memory")}")
          end
          if truthy?("memory_reservation")
            append_arg(pargs, "--memory-reservation #{text("memory_reservation")}")
          end
          if truthy?("memory_swap")
            append_arg(pargs, "--memory-swap #{text("memory_swap")}")
          end
          if truthy?("memory_swappiness")
            append_arg(pargs, "--memory-swappiness #{text("memory_swappiness")}")
          end
          if truthy?("no_healthcheck")
            append_arg(pargs, "--no-healthcheck")
          end
          if key_present?("no_hosts")
            append_arg(pargs, "--no-hosts=#{text("no_hosts")}")
          end
          if truthy?("oom_kill_disable")
            append_arg(pargs, "--oom-kill-disable=#{text("oom_kill_disable")}")
          end
          if truthy?("oom_score_adj")
            append_arg(pargs, "--oom-score-adj #{text("oom_score_adj")}")
          end
          if truthy?("os")
            append_arg(pargs, "--os #{text("os")}")
          end
          if truthy?("passwd")
            append_arg(pargs, "--passwd")
          end
          if truthy?("passwd_entry")
            append_arg(pargs, "--passwd-entry #{text("passwd_entry")}")
          end
          if truthy?("personality")
            append_arg(pargs, "--personality #{text("personality")}")
          end
          if truthy?("pid")
            append_arg(pargs, "--pid #{text("pid")}")
          end
          if truthy?("pid_file")
            append_arg(pargs, "--pid-file #{text("pid_file")}")
          end
          if truthy?("platform")
            append_arg(pargs, "--platform #{text("platform")}")
          end
          if truthy?("preserve_fd")
            list("preserve_fd").each { |item| append_arg(pargs, "--preserve-fd #{PodmanContainer.python_str(item)}") }
          end
          if truthy?("preserve_fds")
            append_arg(pargs, "--preserve-fds #{text("preserve_fds")}")
          end
          if truthy?("privileged")
            append_arg(pargs, "--privileged")
          end
          if truthy?("publish_all")
            append_arg(pargs, "--publish-all")
          end
          if truthy?("rdt_class")
            append_arg(pargs, "--rdt-class #{text("rdt_class")}")
          end
          if truthy?("requires")
            append_arg(pargs, "--requires #{list("requires").map { |item| PodmanContainer.python_str(item) }.join(",")}")
          end
          if truthy?("restart_policy")
            append_arg(pargs, "--restart #{text("restart_policy")}")
          end
          if truthy?("retry")
            append_arg(pargs, "--retry #{text("retry")}")
          end
          if truthy?("retry_delay")
            append_arg(pargs, "--retry-delay #{text("retry_delay")}")
          end
          if truthy?("rm")
            append_arg(pargs, "--rm")
          end
          if truthy?("rmi")
            append_arg(pargs, "--rmi")
          end
          if truthy?("seccomp_policy")
            append_arg(pargs, "--seccomp-policy #{text("seccomp_policy")}")
          end
          if truthy?("security_opt")
            list("security_opt").each { |item| append_arg(pargs, "--security-opt #{PodmanContainer.python_str(item)}") }
          end
          if truthy?("shm_size_systemd")
            append_arg(pargs, "--shm-size-systemd #{text("shm_size_systemd")}")
          end
          if truthy?("sig_proxy")
            append_arg(pargs, "--sig-proxy #{text("sig_proxy")}")
          end
          if truthy?("systemd")
            append_arg(pargs, "--systemd=#{text("systemd").downcase}")
          end
          if truthy?("timeout")
            append_arg(pargs, "--timeout #{text("timeout")}")
          end
          if truthy?("tls_verify")
            append_arg(pargs, "--tls-verify=#{text("tls_verify").downcase}")
          end
          if truthy?("tty")
            append_arg(pargs, "--tty")
          end
          if truthy?("umask")
            append_arg(pargs, "--umask #{text("umask")}")
          end
          if truthy?("unsetenv")
            list("unsetenv").each { |item| append_arg(pargs, "--unsetenv #{PodmanContainer.python_str(item)}") }
          end
          if truthy?("unsetenv_all")
            append_arg(pargs, "--unsetenv-all")
          end
          if truthy?("uts")
            append_arg(pargs, "--uts #{text("uts")}")
          end
          if truthy?("variant")
            append_arg(pargs, "--variant #{text("variant")}")
          end
          if truthy?("volumes_from")
            list("volumes_from").each { |item| append_arg(pargs, "--volumes-from #{PodmanContainer.python_str(item)}") }
          end
          if truthy?("cmd_args")
            list("cmd_args").each { |item| append_arg(pargs, PodmanContainer.python_str(item)) }
          end
          set("podman_args", JSON::Any.new(pargs))
        end

        private def global_args_append(line : String) : Nil
          current = @p["global_args"]?.try(&.as_a?) || [] of JSON::Any
          current << JSON::Any.new(line)
          set("global_args", JSON::Any.new(current))
        end
      end
    end
  end
end
