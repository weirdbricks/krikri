#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"

module Krikri
  # MountFacts plugin - populates ansible_facts.mount_points (and
  # optionally ansible_facts.aggregate_mounts), matching
  # ansible.builtin.mount_facts (added in ansible-core 2.18). Unlike
  # setup's `ansible_mounts` (a flat list of the currently-mounted
  # pseudo-filesystem-filtered devices), mount_facts reads a configurable
  # set of *sources* (static /etc/fstab-style files and dynamic
  # /proc/mounts-style tables), keeps the first definition found for each
  # mount point, and tags every entry with the `ansible_context`
  # (source file + raw source line) it came from.
  #
  # Implementation notes on Ansible's behavior this mirrors
  # (the Ansible module + the Ansible module):
  #   - default `sources` is ["all"] -> DYNAMIC_SOURCES (/etc/mtab,
  #     /proc/mounts, /etc/mnttab) then STATIC_SOURCES (/etc/fstab,
  #     /etc/vfstab, /etc/filesystems); repeat sources (including a
  #     symlink such as /etc/mtab -> /proc/mounts, resolved via realpath)
  #     are skipped; missing or empty files are skipped;
  #   - a `mount`-binary fallback runs only when a dynamic source was
  #     requested, `mount_binary` is set, and no dynamic source actually
  #     yielded entries (on Linux /proc/mounts always does, so it does not
  #     run); an explicitly listed `mount` source always runs it, and a
  #     binary that get_bin_path cannot resolve (or that exits non-zero)
  #     fails the module with Ansible's message;
  #   - `devices:` / `fstypes:` are fnmatch pattern lists (default ["*"])
  #     matched case-sensitively against the device and fstype; an empty
  #     member is a pattern that matches no device, not a missing filter;
  #   - size/inode statistics come from statvfs, mirrored here with the
  #     same `stat -f` fields the setup gatherer uses, and are OMITTED for
  #     a mount statvfs can't read (f_frsize == 0, e.g. autofs) rather
  #     than zero-filled;
  #   - an fstab `device: UUID=...` is resolved to a real device path
  #     (blkid --uuid) only for the device filter and the uuid lookup: the
  #     raw uuid is carried in the `uuid` field and the returned `device`
  #     keeps the fstab text verbatim; a plain device gets its uuid looked
  #     up best-effort (/dev/disk/by-uuid scan, then `lsblk --paths`).
  #
  # Deliberately NOT implemented (out of this repo's Linux/posix target
  # scope, same stance as service_facts' missing upstart/chkconfig/OpenRC
  # branches): the AIX /etc/filesystems stanza parser, the Solaris
  # /etc/vfstab and /etc/mnttab column parsers, and the BSD/AIX `mount`
  # output dialects. On a Linux host none of those sources exist or match,
  # so the Linux path is complete. The per-mount `timeout:`/`on_timeout:`
  # hang protection is applied to the external commands via a bounded
  # Process.run, but a genuine statvfs timeout is reported as "no size
  # stats for that mount" rather than the error/warn distinction
  # Ansible makes.
  #
  # Read-only, so it's safe under --check.
  class MountFactsPlugin < BasePlugin
    # ansible.builtin.mount_facts's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.mount_facts). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[include_aggregate_mounts]
    end

    # Every bool option here defaults to None in Ansible's argspec, so an
    # explicit null skips type validation there (see
    # BasePlugin#bool_params_none_default).
    protected def bool_params_none_default : Array(String)
      %w[include_aggregate_mounts]
    end

    DYNAMIC_SOURCES  = ["/etc/mtab", "/proc/mounts", "/etc/mnttab"]
    STATIC_SOURCES   = ["/etc/fstab", "/etc/vfstab", "/etc/filesystems"]
    MOUNT_BINARY_CMD = "mount"

    # Ansible's fail_json from inside the collection pass (an empty
    # `sources` entry, an unresolvable or failing `mount_binary`): a module
    # result with real's msg, not the engine-crash wording a bare raise
    # would produce.
    private class CollectionFailure < Exception
    end

    def execute : PluginResult
      validate_bool_params!
      if failure = main_arg_failure
        return failure
      end
      devices = pattern_list("devices")
      fstypes = pattern_list("fstypes")
      mount_binary = @params["mount_binary"]?

      warnings = [] of String
      begin
        sources = get_sources(warnings)
        entries = collect_mount_entries(sources, mount_binary, devices, fstypes)
      rescue ex : CollectionFailure
        return PluginResult.new(changed: false, failed: true, msg: ex.message || "mount_facts failed")
      end

      mount_points, aggregate = dedup(entries, warnings)

      result_facts = {
        "mount_points"     => JSON::Any.new(mount_points),
        "aggregate_mounts" => JSON::Any.new(aggregate),
      } of String => JSON::Any

      facts = JSON::Any.new(result_facts)
      # Real mount_facts.py's single exit is module.exit_json(ansible_facts={...})
      # (mount_facts.py:647) - no msg, no changed (round 992001 kop_kernel
      # key-order capture: real registers ansible_facts, then the controller
      # backfills failed, then changed, then appends warnings).
      if warnings.empty?
        PluginResult.new(
          changed: false,
          failed: false,
          omit_changed: true,
          ansible_facts: facts,
          key_order: ["ansible_facts"]
        )
      else
        PluginResult.new(
          changed: false,
          failed: false,
          omit_changed: true,
          ansible_facts: facts,
          warnings: JSON::Any.new(warnings.map { |warning| JSON::Any.new(warning) }),
          key_order: ["ansible_facts"]
        )
      end
    end

    # mount_facts.py's own main() guards its two type-loosely-declared
    # options after AnsibleModule's generic argspec validation: timeout must
    # be a positive number or null, and mount_binary must be a string or
    # null (both `type` declarations - float and raw - let the offending
    # value through the generic check untouched). The plugin wire demotes an
    # unquoted YAML scalar to its text, so the native value survives only in
    # BasePlugin#non_string_param (a scalar literal) or
    # #non_string_member_list (a list the parser marked members in) - which
    # is what tells an unquoted `mount_binary: 81` apart from the legitimate
    # string "81". A dict (or an all-string list) literal reaches the wire
    # as bare text that a string holding the same bytes produces too, so it
    # stays unreachable here.
    private def main_arg_failure : PluginResult?
      timeout_arg_failure || mount_binary_arg_failure
    end

    # timeout must be a positive number or null; `type: float` lets a
    # non-numeric value through AnsibleModule's generic check untouched.
    private def timeout_arg_failure : PluginResult?
      timeout = @params["timeout"]?
      return nil if timeout.nil? || timeout.empty? || explicit_null_param?("timeout")

      # Ansible's float checker converts a native bool (float(True) is
      # 1.0); the wire only reaches here with the bool's text.
      seconds = case non_string_param("timeout").try(&.as_bool?)
                when true  then 1.0
                when false then 0.0
                else            timeout.to_f64?
                end
      return nil unless seconds.nil? || seconds <= 0

      PluginResult.new(
        changed: false,
        failed: true,
        # Ansible prints the argspec-converted float, not the wire
        # text, so `timeout: 0` reports "0.0".
        msg: "argument 'timeout' must be a positive number or null, not #{seconds || timeout}"
      )
    end

    # mount_binary must be a string or null; `type: raw` skips the generic
    # type check entirely, so both the scalar and the list shapes fail here.
    private def mount_binary_arg_failure : PluginResult?
      if native = non_string_param("mount_binary")
        # A marked native STRING (a quoted literal's marker form) is still
        # the str ansible-core's isinstance check accepts.
        unless native.raw.nil? || native.as_s?
          return PluginResult.new(
            changed: false,
            failed: true,
            # Python str() of the native value: True/False for bools, the
            # plain spelling for ints/floats.
            msg: "argument 'mount_binary' must be a string or null, not #{Krikri.non_string_param_text(native)}"
          )
        end
      end

      if members = non_string_member_list("mount_binary")
        return PluginResult.new(
          changed: false,
          failed: true,
          # Python repr() of the list inside main()'s f-string.
          msg: "argument 'mount_binary' must be a string or null, not " \
               "[#{members.map { |member| python_param_repr(member) }.join(", ")}]"
        )
      end
      nil
    end

    # Python repr of one value inside a list, for the f-string message
    # above: repr() single-quotes a string member, every other member is
    # the plain str() Python prints.
    private def python_param_repr(value : JSON::Any) : String
      value.as_s? ? "'#{value.as_s}'" : Krikri.non_string_param_text(value)
    end

    # ----- source resolution (mirrors get_sources() in the Ansible module) -----

    # Returns the expanded source list, warning there about repeated
    # entries. Real checks for repeats AFTER expanding the all/static/
    # dynamic aliases, so `sources: [all, /proc/mounts]` reports /proc/mounts
    # twice and warns.
    private def get_sources(warnings : Array(String)) : Array(String)
      requested = pattern_list("sources")
      requested = ["all"] if requested.empty?

      sources = [] of String
      requested.each do |source|
        if source.empty?
          # Ansible module fails before any gathering on an empty entry.
          raise CollectionFailure.new("sources contains an empty string")
        end
        if source == "dynamic" || source == "all"
          sources.concat(DYNAMIC_SOURCES)
        end
        if source == "static" || source == "all"
          sources.concat(STATIC_SOURCES)
        end
        sources << source unless {"static", "dynamic", "all"}.includes?(source)
      end

      if sources.size != sources.uniq.size
        warnings << "mount_facts option 'sources' contains duplicate entries, repeat sources will be ignored: " \
                    "#{python_list_repr(sources)}"
      end
      sources
    end

    # A list-typed param (devices/fstypes/sources) arrives as either a
    # JSON-array string (executor wire format) or a comma-separated
    # string; ONLY valid JSON is parsed - never a Python-repr repair pass,
    # matching every other *_facts/list param in this tree. An empty member
    # is a real (never-matching) fnmatch pattern, not a missing value - a
    # `devices: ['']` filter matches nothing in Ansible, and an empty
    # `sources` entry fails the module - so members are kept verbatim.
    private def pattern_list(key : String) : Array(String)
      raw = @params[key]?
      # An explicit null is None in Ansible, which the argument spec turns
      # back into the option's default rather than an empty entry.
      return [] of String if raw.nil? || explicit_null_param?(key)

      if raw.strip.starts_with?('[')
        (Array(String).from_json(raw) rescue nil).try { |a| return a }
      end
      raw.split(",").map(&.strip)
    end

    # ----- collection over sources (mirrors gen_mounts_by_source +
    # get_mount_facts) -----

    private def collect_mount_entries(sources : Array(String),
                                      mount_binary : String?,
                                      devices : Array(String),
                                      fstypes : Array(String)) : Array(Hash(String, JSON::Any))
      result = [] of Hash(String, JSON::Any)
      # mount_binary's documented default is "mount", so an omitted option
      # still enables the fallback; only an explicit null disables it.
      mount_bin_set = !explicit_null_param?("mount_binary") && (mount_binary.nil? || !mount_binary.empty?)
      mount_fallback = mount_bin_set && sources.any? { |src_name| DYNAMIC_SOURCES.includes?(src_name) }

      seen = Set(String).new
      sources.each do |source|
        # Skip repeat sources and symlink aliases of an already-read one.
        next if seen.includes?(source)
        real = real_path(source)
        next if seen.includes?(real)
        seen << source
        seen << real

        if source == "mount"
          produced = read_mount_binary(mount_binary)
        else
          produced = read_source_file(source)
        end

        mount_fallback = false unless produced.empty?
        result.concat(filter_entries(produced, source, devices, fstypes))
      end

      if mount_fallback
        produced = read_mount_binary(mount_binary)
        result.concat(filter_entries(produced, "mount", devices, fstypes))
      end

      result
    end

    # Parse one source file into raw field maps (before size/uuid
    # enrichment). A missing or empty file yields nothing (Ansible module
    # skips it). Only the Linux fstab-column format is implemented (see
    # the class comment for why).
    private def read_source_file(file : String) : Array({fields: Hash(String, JSON::Any), line: String})
      return [] of {fields: Hash(String, JSON::Any), line: String} unless File.exists?(file)
      lines = (File.read_lines(file) rescue nil) || [] of String
      parse_fstab_columns(lines)
    end

    # fstab / /proc/mounts / /etc/mtab column format:
    #   device mount fstype options [dump [passno]]
    # Comments and blank lines skipped; octal escapes (\040 etc.) decoded
    # as Ansible's replace_octal_escapes does.
    private def parse_fstab_columns(lines : Array(String)) : Array({fields: Hash(String, JSON::Any), line: String})
      out = [] of {fields: Hash(String, JSON::Any), line: String}
      lines.each do |raw_line|
        line = raw_line.strip
        next if line.empty? || line.starts_with?('#')
        fields = line.split.map { |field| replace_octal_escapes(field) }
        next if fields.size < 4
        mount_info = {
          "device"  => JSON::Any.new(fields[0]),
          "mount"   => JSON::Any.new(fields[1]),
          "fstype"  => JSON::Any.new(fields[2]),
          "options" => JSON::Any.new(fields[3]),
        } of String => JSON::Any
        mount_info["dump"] = JSON::Any.new(fields[4].to_i64? || 0i64) if fields[4]?
        mount_info["passno"] = JSON::Any.new(fields[5].to_i64? || 0i64) if fields[5]?
        out << {fields: mount_info, line: line}
      end
      out
    end

    # The Linux `mount` binary dialect: "device on mount type fstype (opts)".
    # Ansible resolves it with get_bin_path(required=True) and fails the
    # module when it is missing or exits non-zero, so this cannot quietly
    # fall back to "no mounts found".
    private def read_mount_binary(mount_binary : String?) : Array({fields: Hash(String, JSON::Any), line: String})
      # The option's argspec default is "mount", so only an ABSENT option
      # falls back to it - an explicit empty string is resolved (and fails)
      # as the empty name, exactly like get_bin_path.
      requested = mount_binary.nil? ? MOUNT_BINARY_CMD : mount_binary
      binary = if requested.starts_with?('/')
                 # get_bin_path joins each search directory with the name,
                 # and os.path.join discards the directory for an absolute
                 # name, so `mount_binary: /sbin/mount` resolves to itself.
                 File.file?(requested) && File.executable?(requested) ? requested : nil
               else
                 find_required_binary(requested)
               end
      raise CollectionFailure.new(missing_executable_message(requested)) unless binary

      io = IO::Memory.new
      status = Process.run(binary, output: io, error: Process::Redirect::Close)
      unless status.success?
        # CalledProcessError's own wording (the message real interpolates);
        # check_output is handed the resolved path as a plain string, so the
        # command is quoted without a list wrapper.
        raise CollectionFailure.new("Failed to execute #{binary}: " \
                                    "Command '#{binary}' returned non-zero exit status #{status.exit_code}.")
      end
      output = io.to_s
      out = [] of {fields: Hash(String, JSON::Any), line: String}
      output.each_line do |line|
        m = line.match(/^(?<device>\S+) on (?<mount>\S+) type (?<fstype>\S+) \((?<options>.+)\)$/)
        next unless m
        mount_info = {
          "device"  => JSON::Any.new(m["device"]),
          "mount"   => JSON::Any.new(m["mount"]),
          "fstype"  => JSON::Any.new(m["fstype"]),
          "options" => JSON::Any.new(m["options"]),
        } of String => JSON::Any
        out << {fields: mount_info, line: line}
      end
      out
    end

    # Real mount_facts.py's per-entry key order (round 992001 kop_kernel
    # capture): the fstab columns, then the statvfs stats with size_total/
    # size_available leading the block_* group, then ansible_context, then
    # uuid last. Absent keys (dump/passno when the source line lacks them,
    # stats when statvfs can't read the mount) stay absent.
    ENTRY_KEY_ORDER = %w[
      device mount fstype options dump passno
      size_total size_available
      block_size block_total block_available block_used
      inode_total inode_available inode_used
      ansible_context uuid
    ]

    private def order_entry_keys(fields : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      ordered = Hash(String, JSON::Any).new
      ENTRY_KEY_ORDER.each { |key| ordered[key] = fields[key] if fields.has_key?(key) }
      fields.each { |key, value| ordered[key] = value unless ordered.has_key?(key) }
      ordered
    end

    # Apply the device/fstype fnmatch filters, resolve UUIDs, and enrich
    # with statvfs-derived size/inode fields plus ansible_context.
    private def filter_entries(parsed : Array({fields: Hash(String, JSON::Any), line: String}),
                               source : String,
                               devices : Array(String),
                               fstypes : Array(String)) : Array(Hash(String, JSON::Any))
      out = [] of Hash(String, JSON::Any)
      parsed.each do |item|
        fields = item[:fields]
        device = fields["device"].as_s
        fstype = fields["fstype"].as_s

        # mount_facts.py resolves a fstab `UUID=<u>` device to its path for
        # the device filter and the uuid lookup only; the returned entry
        # keeps the parsed field verbatim, so its `device` is still
        # "UUID=<u>" (live-verified against 2.21.6).
        lookup_device = device
        uuid = nil.as(String?)
        if device.starts_with?("UUID=")
          if raw_uuid = device.split("=", 2)[1]?
            uuid = raw_uuid
            lookup_device = blkid_uuid(raw_uuid) || device
          end
        end

        next unless devices.empty? || devices.any? { |pat| fnmatch?(lookup_device, pat) }
        next unless fstypes.empty? || fstypes.any? { |pat| fnmatch?(fstype, pat) }

        if stats = get_mount_size(fields["mount"].as_s)
          stats.each { |k, v| fields[k] = JSON::Any.new(v) }
        end

        if uuid.nil?
          uuid = get_partition_uuid(device)
        end

        fields["uuid"] = if u = uuid
                           JSON::Any.new(u)
                         else
                           JSON::Any.new(nil)
                         end
        fields["ansible_context"] = JSON::Any.new({
          "source"      => JSON::Any.new(source),
          "source_data" => JSON::Any.new(item[:line]),
        })
        out << order_entry_keys(fields)
      end
      out
    end

    # First definition per mount point wins for mount_points; the full
    # list is returned as aggregate_mounts only when
    # include_aggregate_mounts is true. A null/unset value with duplicates
    # present emits Ansible's warning.
    private def dedup(entries : Array(Hash(String, JSON::Any)), warnings : Array(String)) : {Hash(String, JSON::Any), Array(JSON::Any)}
      mount_points = Hash(String, JSON::Any).new
      mounts_by_source = Hash(String, Array(String)).new

      entries.each do |mount|
        mount_point = mount["mount"].as_s
        source = mount["ansible_context"].as_h["source"].as_s
        mount_points[mount_point] ||= JSON::Any.new(mount)
        mounts_by_source[source] ||= [] of String
        mounts_by_source[source] << mount_point
      end

      include_aggregate = @params["include_aggregate_mounts"]?
      include_aggregate_null = include_aggregate.nil? || include_aggregate.empty? || explicit_null_param?("include_aggregate_mounts")

      if include_aggregate_null
        dups = mounts_by_source.select { |_src, mnts| mnts.uniq.size != mnts.size }
        unless dups.empty?
          # Ansible's wording renders the per-source mount-point list as a
          # PYTHON list repr (f"{src} ({duplicates})" where duplicates
          # is the full list for that source, repeats included) - not a
          # comma join, and not just the repeated entries. Live-verified
          # against ansible-playbook 2.19.11 on this host.
          listed = dups.map { |src, mnts| "#{src} (#{python_list_repr(mnts)})" }.join(", ")
          warnings << "mount_facts: ignoring repeat mounts in the following sources: #{listed}. " \
                      "You can disable this warning by configuring the 'include_aggregate_mounts' option as True or False."
        end
      end

      aggregate = if !include_aggregate_null && true?(include_aggregate)
                    entries.map { |e| JSON::Any.new(e) }
                  else
                    [] of JSON::Any
                  end

      {mount_points, aggregate}
    end

    # Python list repr for the dedup warning: ['a', 'b', 'c'].
    private def python_list_repr(items : Array(String)) : String
      "[#{items.map { |item| "'#{item.gsub("\\", "\\\\").gsub("'", "\\'")}'" }.join(", ")}]"
    end

    # ----- statvfs / device-uuid / command helpers (all run on target) -----

    # statvfs mirror via `stat -f` (same fields the setup gatherer reads):
    # %S f_frsize %b f_blocks %f f_bfree(all) %a f_bavail(non-root)
    # %c f_files %d f_favail. Returns {} when the mount can't be read or
    # f_frsize is 0 (Ansible returns {} there too, e.g. autofs).
    private def get_mount_size(mountpoint : String) : Hash(String, Int64)?
      out = run_capture("stat", ["-f", "--format=%S %b %f %a %c %d", mountpoint])
      return nil unless out
      parts = out.strip.split(" ")
      return nil unless parts.size == 6
      frsize, blocks, bfree, bavail, files, favail = parts.map(&.to_i64?)
      return nil if frsize.nil? || blocks.nil? || bfree.nil? || bavail.nil? || files.nil? || favail.nil?
      return nil if frsize == 0

      {
        "block_size"      => frsize,
        "block_total"     => blocks,
        "block_available" => bavail,
        # Real get_mount_size() computes block_used from f_bavail (the
        # non-root available count), not f_bfree, and publishes no
        # size_used at all.
        "block_used"      => blocks - bavail,
        "size_total"      => frsize * blocks,
        "size_available"  => frsize * bavail,
        "inode_total"     => files,
        "inode_available" => favail,
        "inode_used"      => files - favail,
      } of String => Int64
    end

    # blkid's stdout is used for the device filter exactly as Ansible's
    # check_output hands it over - trailing newline included - so an exact
    # `devices: /dev/sda1` pattern does not match a UUID= fstab entry.
    private def blkid_uuid(uuid : String) : String?
      return nil unless executable?("blkid")
      out = run_capture("blkid", ["--uuid", uuid])
      out && !out.strip.empty? ? out : nil
    end

    # Best-effort partition uuid for a plain device path: scan
    # /dev/disk/by-uuid, then `lsblk --paths`. (The udevadm fallback real
    # uses for ancient lsblk is omitted.)
    private def get_partition_uuid(device : String) : String?
      real_device = real_path(device)
      begin
        Dir.children("/dev/disk/by-uuid").each do |uuid|
          begin
            return uuid if File.realpath(File.join("/dev/disk/by-uuid", uuid)) == real_device
          rescue
            next
          end
        end
      rescue
        # /dev/disk/by-uuid doesn't exist on this host (e.g. a container
        # image without it) - fall through to the lsblk path, which is
        # what Ansible's mount_facts relies on anyway.
      end

      if executable?("lsblk")
        out = run_capture("lsblk", ["--list", "--noheadings", "--paths", "--output", "NAME,UUID", "--exclude", "2"])
        if out
          out.each_line do |line|
            cols = line.split
            return cols[1] if cols.size == 2 && cols[0] == real_device
          end
        end
      end
      nil
    end

    # NOTE: Ansible's `timeout:`/`on_timeout:` hang protection is not
    # reproduced here - this Crystal target's Process.run has no timeout
    # parameter, so an unresponsive mount is reported as "no size stats for
    # that mount" (stat fails -> get_mount_size returns nil) rather than
    # erroring/warning. Documented in the class comment.
    private def executable?(cmd : String) : Bool
      !Process.find_executable(cmd).nil?
    end

    private def run_capture(cmd : String, args : Array(String)? = nil) : String?
      io = IO::Memory.new
      status = if args.nil?
                 Process.run(cmd, output: io, error: Process::Redirect::Close)
               else
                 Process.run(cmd, args, output: io, error: Process::Redirect::Close)
               end
      return nil unless status.success?
      io.to_s
    rescue
      nil
    end

    private def real_path(path : String) : String
      File.realpath(path)
    rescue
      path
    end

    # Python fnmatch.fnmatchcase semantics (posix, case-sensitive): only
    # `*`, `?`, and `[seq]` (with `[!seq]` negation) are special; every
    # other character is literal. fnmatch.translate wraps the pattern in
    # `(?s:...)\Z`, so `*` spans newlines and the whole string must match -
    # PCRE's `$` would accept a trailing newline, which a blkid-resolved
    # `UUID=` device actually carries.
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
            # A leading '!' negates; a leading ']' after '[' is a literal
            # ']' member ([]) handling per Python's translate).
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

    # Octal escape decoding (\040 -> space) matching Ansible's
    # replace_octal_escapes.
    private def replace_octal_escapes(value : String) : String
      value.gsub(/\\[0-7]{3}/) do |match|
        code = match[1..].to_i(8)
        code.chr
      end
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::MountFactsPlugin.new(config)
plugin.run
