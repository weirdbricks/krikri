#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/bool_conversion"
require "../src/krikri/plugin_helpers/python_lib_gate"

module Krikri
  # Seport plugin - manages an SELinux port type mapping via `semanage
  # port`. Compatible with Ansible's community.general.seport (verified
  # shape against ansible-playbook's own module docs; found missing
  # entirely - round171's robertdebock.haproxy - which silently dropped
  # the whole gated task instead of resolving it, since a task whose
  # module has no plugin never even reaches its own when: evaluation
  # here).
  #
  # Real seport.py binds libselinux/libsemanage directly; this shells
  # out to `semanage port` instead, matching this codebase's general
  # SELinux/RPM CLI-tool approach (see seboolean.cr/rpm_key.cr).
  #
  # Supported parameters:
  # - ports: required. A single port/range or a comma-separated list
  #   (e.g. "80", "80-81", "80,443").
  # - proto: required. tcp/udp/dccp/sctp (Ansible's choices; case-sensitive,
  #   like Ansible's argument_spec check).
  # - setype: required. The SELinux port type to assign.
  # - state: default "present". present adds/reassigns the mapping;
  #   absent removes it (only if it currently belongs to setype).
  # - reload: default true. Real hands it to seobject's set_reload, i.e.
  #   whether the running policy is reloaded after the commit; `semanage
  #   port` always reloads on commit, so it has no CLI equivalent here.
  # - local: default false. Work with local modifications only: it
  #   narrows the record set the changed verdict reads, not the write.
  # - ignore_selinux_state: default false. Skips the "SELinux enabled"
  #   pre-check.
  #
  # The behaviour below tracks the community.general release krikri's
  # rounds pin (12.5.0), which decides changed by EXACT membership in the
  # (setype, proto) entry list; the range-containment rule newer releases
  # grew (_port_is_covered) would report an already-covered range as ok
  # where the pinned module reports it changed (issue #2656).
  class SeportPlugin < BasePlugin
    def execute : PluginResult
      ports_param = @params["ports"]?
      return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: ports") unless ports_param

      proto = @params["proto"]?
      return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: proto") unless proto

      setype = @params["setype"]?
      return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: setype") unless setype

      # Ansible's argument_spec rejects these at module init - before the
      # python-lib import check, the SELinux-enabled gate, anything
      # (podman-diff harness R4/R5/R11: Ansible reports the proto/state
      # choices failure and the bool-conversion failure against a host
      # with no SELinux at all, while this plugin reached the
      # "SELinux is disabled" gate first, so an invalid value against a
      # real SELinux host would have slipped past validation).
      proto = proto.not_nil!
      unless ["tcp", "udp", "dccp", "sctp"].includes?(proto)
        return PluginResult.new(changed: false, failed: true,
          msg: "value of proto must be one of: tcp, udp, dccp, sctp, got: #{proto}")
      end

      # Case-sensitive like Ansible's choices check (state: Present is a
      # real-args failure, not a silently-accepted alias).
      state = @params["state"]? || "present"
      unless ["absent", "present"].includes?(state)
        return PluginResult.new(changed: false, failed: true,
          msg: "value of state must be one of: absent, present, got: #{state}")
      end

      if bad_bool = @params["ignore_selinux_state"]?
        conversion = PluginHelpers::BoolConversion
        unless conversion.convertible?(bad_bool)
          return PluginResult.new(changed: false, failed: true,
            msg: conversion.error("ignore_selinux_state", "str", conversion.detail(bad_bool)))
        end
      end
      ignore_selinux_state = true?(@params["ignore_selinux_state"]?)

      # Real seport.py's module-level import gates, in their own order:
      # `import selinux` -> missing_required_lib("libselinux-python"),
      # then `import seobject` -> missing_required_lib("policycoreutils-python"),
      # both before the runtime-state check. This plugin shells out to
      # `semanage` instead of binding the libraries, so it used to sail
      # past a target whose python lacks them and report its own
      # downstream state instead (issue #1416, dtoch56.ssh: Ansible
      # failed on the gate while krikri reported the task ok).
      if gate = Krikri.missing_python_library("libselinux-python", "selinux", Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python)
        return PluginResult.new(changed: false, failed: true, msg: gate[:msg])
      end
      if gate = Krikri.missing_python_library("policycoreutils-python", "seobject", Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python)
        return PluginResult.new(changed: false, failed: true, msg: gate[:msg])
      end

      unless ignore_selinux_state
        enforce = remote_exec("getenforce")
        if enforce[:exit_code] != 0 || enforce[:stdout].strip.downcase == "disabled"
          return PluginResult.new(changed: false, failed: true, msg: "SELinux is disabled on this host.")
        end
      end

      # ports comes through as a plain string for a scalar task param,
      # or Crystal's Array#to_s rendering ("[\"80\", \"443\"]") for a
      # YAML list - strip any of that formatting down to a bare
      # comma-separated port list either way.
      ports = ports_param.gsub(/[\[\]"]/, "").split(',').map(&.strip).reject(&.empty?)
      return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: ports") if ports.empty?

      # `local: true` narrows WHICH records the changed verdict reads:
      # real passes it to seobject's get_all_by_type(locallist=local), so
      # a port the shipped policy already covers is still "changed" for
      # local: true (live-verified on Rocky 10 with community.general
      # 12.5.0: `ports: 22, setype: ssh_port_t, local: true` is changed
      # while the same task with local: false is ok). `semanage port -l
      # -C` is that same local-only record set - the added record shows
      # up there and the local listing is empty again once it is deleted.
      local = true?(@params["local"]?)
      listing = remote_exec(local ? "semanage port -l -C" : "semanage port -l")
      unless listing[:exit_code] == 0
        return PluginResult.new(changed: false, failed: true, msg: "Failed to list SELinux port mappings: #{listing[:stderr]}")
      end

      # Real seport.py (supports_check_mode=True) answers "changed" from
      # read-only libsemanage queries alone and skips add/modify/delete in
      # check mode - the mutation commands must never run under --check.
      # This plugin shells out to `semanage`, so check mode has to be
      # honored here explicitly: otherwise a --check run both mutates the
      # host and hits the mutation paths' own failure modes (issue #757).
      check_mode = true?(@params["_ansible_check_mode"]?)

      # Both branches compare the requested text against the (setype,
      # proto) entry list VERBATIM (`if port in ports_by_type`), never by
      # range containment: community.general 12.5.0's seport.py has no
      # _port_is_covered at all - a "20-30" request under
      # reserved_port_t's "1-511" entry is changed, and a non-numeric
      # `ports:` entry is compared as text (so state=absent on one is ok,
      # never a parse failure). The entry strings are exactly what a
      # `semanage port -l` line lists, one per port/range.
      records = parse_port_records(listing[:stdout])
      entries = records.select { |record| record[:proto] == proto && record[:setype] == setype }.map { |record| record[:entry] }

      # The add-vs-modify choice is real's semanage_port_get_type(): an
      # EXACT (low, high, proto) lookup in get_all(), which reads the
      # WHOLE store even when local: true narrowed the list above - and
      # real only reaches it on the write path, so a --check run needs no
      # second read either.
      all_records = records
      if local && !check_mode
        full = remote_exec("semanage port -l")
        return PluginResult.new(changed: false, failed: true, msg: "Failed to list SELinux port mappings: #{full[:stderr]}") unless full[:exit_code] == 0
        all_records = parse_port_records(full[:stdout])
      end

      changed = false
      ports.each do |port|
        if state == "absent"
          # Real's delete branch: nothing to do unless the requested text
          # is an exact entry of the target type. It never parses the
          # entry, so a non-numeric one is simply ok.
          next unless entries.includes?(port)
          changed = true
          next if check_mode
          result = remote_exec("semanage port -d -t #{shell_single_quote(setype)} -p #{shell_single_quote(proto)} #{shell_single_quote(port)}")
          return mutation_failure(result) unless result[:exit_code] == 0
          next
        end

        # state=present: an exact entry of the target type already covers
        # the request.
        next if entries.includes?(port)
        changed = true
        next if check_mode

        request = parse_port_range(port)
        unless request
          # Real's semanage_port_get_type int() parse, reached only on
          # the write path (a --check run never gets here), wrapped by
          # fail_json's "ExceptionClass: message" prefix.
          return PluginResult.new(changed: false, failed: true,
            msg: "ValueError: invalid literal for int() with base 10: '#{port}'\n")
        end
        exact = all_records.find { |record| record[:proto] == proto && record[:lo] == request[:lo] && record[:hi] == request[:hi] }
        flag = exact ? "-m" : "-a"
        result = remote_exec("semanage port #{flag} -t #{shell_single_quote(setype)} -p #{shell_single_quote(proto)} #{shell_single_quote(port)}")
        return mutation_failure(result) unless result[:exit_code] == 0
      end

      # exit_json(**result) with seport.py's own dict: the four echoed
      # params plus changed (issue #2656 - a registered seport result used
      # to carry only changed/msg, so any later task reading .ports,
      # .proto, .setype or .state saw an undefined attribute).
      PluginResult.new(changed: changed, failed: false, msg: "",
        ports: ports, proto: proto, setype: setype, state: state,
        key_order: ["ports", "proto", "setype", "state", "changed"])
    end

    # A failing add/modify/delete, the way real reports it: seport.py's
    # except clause re-raises libsemanage's own text through fail_json's
    # "ExceptionClass: message" prefix, and `semanage`'s CLI prints that
    # same text on its stderr - live-verified against 12.5.0 on Rocky 10,
    # where both sides report "ValueError: Port tcp/22 is defined in
    # policy, cannot be deleted\n". fail_json leaves changed false even
    # when an earlier port of the same task was written.
    private def mutation_failure(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: result[:stderr])
    end

    # `semanage port -l` prints one type per line, e.g.
    # "http_port_t     tcp      80, 81, 443, 488, 1988, 8008, 8009, 8443, 9000"
    # - one record per port/range entry, with the entry kept verbatim for
    # real seport's exact-string absent comparison.
    private def parse_port_records(listing : String) : Array(NamedTuple(setype: String, proto: String, entry: String, lo: Int32, hi: Int32))
      records = [] of NamedTuple(setype: String, proto: String, entry: String, lo: Int32, hi: Int32)
      listing.each_line do |line|
        parts = line.split(/\s+/, 3)
        next if parts.size < 3
        setype, line_proto, port_list = parts[0], parts[1], parts[2]
        port_list.split(',').each do |entry|
          entry = entry.strip
          next if entry.empty?
          range = parse_port_range(entry)
          next unless range
          records << {setype: setype, proto: line_proto.downcase, entry: entry,
                      lo: range[:lo], hi: range[:hi]}
        end
      end
      records
    end

    # Real seport's _parse_port_range: a port or "low-high" range string
    # as (low, high); nil for anything int() would reject.
    private def parse_port_range(port : String) : NamedTuple(lo: Int32, hi: Int32)?
      parts = port.split("-", 2)
      lo = parts[0].to_i?
      return nil unless lo
      hi = parts.size == 2 ? parts[1].to_i? : lo
      return nil unless hi
      {lo: lo, hi: hi}
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::SeportPlugin.new(config)
plugin.run
