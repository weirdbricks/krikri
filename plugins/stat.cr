#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/stat_fields"
require "../src/krikri/plugin_helpers/file_attributes"

module Krikri
  # Stat plugin - retrieves file/filesystem status.
  # Compatible with Ansible's ansible.builtin.stat module.
  #
  # - path: path to stat (required, aliases: dest, name - matches
  #   Ansible's own argument_spec)
  # - follow: follow symlinks (default: false)
  # - get_checksum: compute a checksum of the file (default: true)
  # - checksum_algorithm: md5, sha1 (default), sha224, sha256, sha384,
  #   or sha512 (aliases: checksum, checksum_algo); anything else fails
  #   the task with Ansible's own invalid-choice message
  # - get_mime: mimetype/charset via `file --mime-type --mime-encoding`
  #   (default: true, matching Ansible; aliases: mime, mime_type,
  #   mime-type)
  # - get_attributes: lsattr flags via `lsattr -vd` (default: true,
  #   matching Ansible; aliases: attr, attributes)
  # - get_selinux_context: SELinux context as [user, role, type, range]
  #   (default: false, 2.21's new param); [null, null, null, null] when
  #   SELinux is disabled, matching AnsibleModule#selinux_context's
  #   selinux_initial_context fallback
  #
  # get_mime/get_attributes both shell out - not a missed native-conversion
  # opportunity like stat's own core fields used to be, but the same thing
  # Ansible's own the Ansible module does: neither `file` nor
  # `lsattr` has a native Crystal (or Python stdlib) equivalent. Parsing
  # logic lives in `plugin_helpers/file_attributes.cr` (unit tested); this
  # plugin only runs the two commands via the existing local/remote
  # `remote_exec` split and swallows any failure into Ansible's own
  # documented fallback values (mimetype/charset "unknown"; version nil,
  # attr_flags "", attributes []) rather than failing the task - matches a
  # filesystem that doesn't support lsattr (e.g. tmpfs) or a `file`/`lsattr`
  # binary that isn't installed, verified against a ansible-playbook
  # run on exactly such a path.
  #
  # Native stat()/lstat() + hashlib-equivalent checksums (via
  # BasePlugin#native_stat/#native_checksum) rather than shelling to
  # `stat`/`md5sum`/`sha1sum`/`sha256sum`/`test -r`/`readlink` - matches
  # Ansible's own stat module, which uses Python's os.stat() and
  # hashlib natively rather than shelling out too. Measured ~28x faster
  # per invocation than the previous shell-based implementation (5
  # subprocess spawns per call).
  #
  # This is always a read-only, never-`changed` module - like
  # Ansible's stat, it exists to feed `register:` + `when:`, not to make
  # changes itself.
  class StatPlugin < BasePlugin
    # ansible-core 2.19.11's registered stat result key order -
    # live-verified via `{{ r | to_json }}` on a registered stat: task:
    # changed, stat, failed (failed: false appended by _return_formatted;
    # identical on a missing path and in check mode). krikri's success
    # result carries no `failed` key on the wire (PluginResult only
    # emits it when failed or failed_flag is set), so the listed tail
    # key is skipped today but stays pinned for when it is added.
    private SUCCESS_KEY_ORDER = %w[changed stat failed]

    # ansible.builtin.stat's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.stat). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[follow get_checksum get_mime get_attributes get_selinux_context]
    end

    protected def bool_param_aliases : Hash(String, String)
      {
        "attr"       => "get_attributes",
        "attributes" => "get_attributes",
        "mime"       => "get_mime",
        "mime_type"  => "get_mime",
        "mime-type"  => "get_mime",
      }
    end

    # ansible.builtin.stat's argument_spec aliases, in the spec's own
    # declaration order: path(dest, name), get_mime(mime, mime_type,
    # mime-type), get_attributes(attr, attributes) and
    # checksum_algorithm(checksum, checksum_algo). Resolved at
    # construction by BasePlugin#resolve_param_aliases!, so an alias
    # spelling reaches every read below as its canonical key.
    PARAM_ALIASES = {
      "path"               => ["dest", "name"],
      "get_mime"           => ["mime", "mime_type", "mime-type"],
      "get_attributes"     => ["attr", "attributes"],
      "checksum_algorithm" => ["checksum", "checksum_algo"],
    }

    def initialize(config : JSON::Any)
      super(config)
      resolve_param_aliases!(PARAM_ALIASES)
    end

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      path = @params["path"]?
      unless path
        return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: path")
      end
      # ansible's `path`-type args run os.path.expandvars before
      # os.path.expanduser, so `$HOME/...` and `${VAR}/...` must resolve
      # before tilde handling - otherwise `$HOME/.bashrc` reports
      # exists: false (issue #373).
      path = expand_tilde(expand_dollar_vars(path))
      validate_bool_params!

      follow = true?(@params["follow"]?, default: false)
      get_checksum = true?(@params["get_checksum"]?, default: true)
      get_mime = true?(@params["get_mime"]?, default: true)
      get_attributes = true?(@params["get_attributes"]?, default: true)
      get_selinux_context = true?(@params["get_selinux_context"]?, default: false)
      algorithm = @params["checksum_algorithm"]? || "sha1"

      # Ansible's argument_spec validates checksum_algorithm against
      # its choices list at module setup and fails the task with exactly
      # this message (live-verified against ansible-core 2.19.4) -
      # previously an invalid algorithm silently fell through to SHA1
      # instead.
      stat_algorithms = ["md5", "sha1", "sha224", "sha256", "sha384", "sha512"]
      unless stat_algorithms.includes?(algorithm)
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "value of checksum_algorithm must be one of: #{stat_algorithms.join(", ")}, got: #{algorithm}"
        )
      end

      stat_or_errno = native_stat_ex(path, follow)
      if stat_or_errno.is_a?(Errno)
        # ENOENT is the only errno real stat.py treats as a successful
        # exists: false; every other OSError fails with strerror as the
        # message ("Not a directory" for a file-parent path, "Permission
        # denied" for an unreadable ancestor, ...).
        unless stat_or_errno == Errno::ENOENT
          # ansible's stat.py fails with strerror as msg, and its [ERROR]
          # header appends the OSError text ([Errno N] strerror: b'path')
          # composed from msg plus exception - carry that detail along.
          res = PluginResult.new(changed: false, failed: true, msg: stat_or_errno.message)
          res.extra["exception"] = JSON::Any.new("[Errno #{stat_or_errno.value}] #{stat_or_errno.message}: b'#{path}'")
          return res
        end
        return PluginResult.new(changed: false, failed: false, msg: "", stat: {"exists" => false}, key_order: SUCCESS_KEY_ORDER)
      end
      stat_hash = stat_or_errno.as?(Hash(String, JSON::Any))
      unless stat_hash
        return PluginResult.new(changed: false, failed: false, msg: "", stat: {"exists" => false}, key_order: SUCCESS_KEY_ORDER)
      end

      stat_hash["readable"] = JSON::Any.new(File::Info.readable?(path))
      stat_hash["writeable"] = JSON::Any.new(File::Info.writable?(path))
      stat_hash["executable"] = JSON::Any.new(File::Info.executable?(path))

      is_link = stat_hash["islnk"].as_bool
      is_regular = stat_hash["isreg"].as_bool

      # stat.py adds lnk_source/lnk_target right after the access-check
      # booleans and looks pw_name/gr_name up only after that, so on a
      # symlink the pair sits BETWEEN them - `{{ r.stat | to_json }}` and
      # `r.stat.keys()` render that insertion order verbatim (issue #2644:
      # krikri answered `... executable, pw_name, gr_name, lnk_target,
      # lnk_source`).
      add_symlink_fields(stat_hash, path) if is_link
      move_owner_names_last(stat_hash)
      add_checksum(stat_hash, path, algorithm) if get_checksum && is_regular
      add_mime(stat_hash, path) if get_mime
      add_attributes(stat_hash, path) if get_attributes
      if selinux_failure = (add_selinux_context(stat_hash, path) if get_selinux_context)
        return selinux_failure
      end

      PluginResult.new(changed: false, failed: false, msg: "", stat: stat_hash, key_order: SUCCESS_KEY_ORDER)
    end

    # Ansible emits pw_name/gr_name after the access-check booleans.
    private def move_owner_names_last(stat_hash : Hash(String, JSON::Any)) : Nil
      {"pw_name", "gr_name"}.each do |key|
        if value = stat_hash.delete(key)
          stat_hash[key] = value
        end
      end
    end

    private def add_symlink_fields(stat_hash : Hash(String, JSON::Any), path : String) : Nil
      raw_target = File.readlink(path)
      resolved_target = begin
        File.realpath(path)
      rescue
        # A dangling symlink has no resolvable realpath - Ansible's
        # os.path.realpath() doesn't raise for this either: posixpath's
        # _joinrealpath resolves the components that DO exist and keeps
        # the rest lexically, so `link -> target` next to the link
        # reports <dir>/target. Answering the raw target instead reported
        # a bare relative name for a relative link (and left "." / ".."
        # components uncollapsed for an absolute one).
        dangling_link_source(path, raw_target)
      end

      stat_hash["lnk_source"] = JSON::Any.new(resolved_target)
      stat_hash["lnk_target"] = JSON::Any.new(raw_target)
    end

    # os.path.realpath's lenient answer for a link whose target does not
    # exist: the target joined onto the link's own directory (a relative
    # target never resolves against the process cwd), made absolute and
    # lexically normalized - what Python's abspath/normpath tail does
    # after _joinrealpath gives up on the missing components.
    private def dangling_link_source(path : String, target : String) : String
      File.expand_path(target.starts_with?('/') ? target : File.join(File.dirname(path), target))
    rescue File::Error
      target
    end

    private def add_checksum(stat_hash : Hash(String, JSON::Any), path : String, algorithm : String) : Nil
      stat_hash["checksum"] = JSON::Any.new(native_checksum(path, algorithm))
    rescue
      # Matches the previous shell implementation's behavior: a checksum
      # failure (e.g. a permission-denied read) just omits the field
      # rather than failing the whole task.
    end

    private def add_mime(stat_hash : Hash(String, JSON::Any), path : String) : Nil
      result = remote_exec("file --mime-type --mime-encoding #{shell_single_quote(path)}")
      mimetype, charset = result[:exit_code] == 0 ? PluginHelpers::FileAttributes.parse_mime(result[:stdout]) : {"unknown", "unknown"}
      stat_hash["mimetype"] = JSON::Any.new(mimetype)
      stat_hash["charset"] = JSON::Any.new(charset)
    end

    private def add_attributes(stat_hash : Hash(String, JSON::Any), path : String) : Nil
      result = remote_exec("lsattr -vd #{shell_single_quote(path)}")
      version, attr_flags, attributes = result[:exit_code] == 0 ? PluginHelpers::FileAttributes.parse_lsattr(result[:stdout]) : {nil, "", [] of String}
      stat_hash["version"] = version ? JSON::Any.new(version) : JSON::Any.new(nil)
      stat_hash["attributes"] = JSON::Any.new(attributes.map { |attribute| JSON::Any.new(attribute) })
      stat_hash["attr_flags"] = JSON::Any.new(attr_flags)
    end

    # AnsibleModule#selinux_context: [user, role, type, range] via
    # lgetfilecon_raw when SELinux is enabled (l-prefix semantics - the
    # path is NOT followed through symlinks), else the all-None
    # selinux_initial_context. A retrieval OSError on an enabled host
    # fails the task ("Failed to retrieve selinux context."); a -1
    # return just leaves the all-None context. `ls -Zd` is the
    # read-only stand-in for lgetfilecon_raw (same l-prefix semantics
    # file.cr's own context reader uses), and the context is split at 4
    # parts exactly like Ansible's own `context.split(':', 3)` (the MLS
    # level may contain ':').
    private def add_selinux_context(stat_hash : Hash(String, JSON::Any), path : String) : PluginResult?
      none_context = all_none_selinux_context
      unless selinux_enabled?
        stat_hash["selinux_context"] = JSON::Any.new(none_context)
        return nil
      end

      # BasePlugin's shared reader: lgetfilecon_raw's l-semantics via
      # `ls -Zd`, split the way Ansible's own `context.split(':', 3)`
      # does - so an MLS policy's 4th (level) part stays its own entry.
      # A nil here means SELinux is on but the context is unreadable, the
      # case Ansible fails with "Failed to retrieve selinux context."
      unless parts = current_selinux_context(path)
        return PluginResult.new(changed: false, failed: true, msg: "Failed to retrieve selinux context.")
      end

      stat_hash["selinux_context"] = JSON::Any.new(parts.map { |part| JSON::Any.new(part) })
      nil
    end

    # AnsibleModule#selinux_initial_context: THREE None parts, plus the
    # selevel placeholder only when the policy is MLS-enabled
    # (`if self.selinux_mls_enabled(): append(None)`). A non-SELinux or
    # non-MLS host therefore answers a 3-element list - krikri used to
    # answer 4 everywhere, which a `get_selinux_context: true` stat result
    # renders as `[null, null, null, null]` where real prints three
    # (issue #2644).
    private def all_none_selinux_context : Array(JSON::Any)
      parts = 3
      parts += 1 if selinux_mls_enabled?
      Array.new(parts) { JSON::Any.new(nil) }
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::StatPlugin.new(config)
plugin.run
