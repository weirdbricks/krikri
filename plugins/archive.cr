#!/usr/bin/env crystal

require "json"
require "set"
require "crystar"
require "compress/gzip"
require "compress/zip"
require "xz"
require "bz2"
require "system/user"
require "system/group"
require "openssl/digest"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/archive_paths"

module Krikri
  # Archive plugin - compresses/archives files and directories.
  # Compatible with Ansible's archive module - registered here as
  # community.general.archive, matching its real FQCN (it lives in the
  # separate community.general collection, not ansible-core itself -
  # verified via `ansible-doc archive`, not assumed as ansible.builtin.*
  # like most other plugins in this codebase).
  #
  # Supported parameters:
  # - path: comma-separated list of paths/shell-globs to archive (required)
  # - dest: destination archive file path (required)
  # - format: bz2 | gz (default) | tar | xz | zip
  # - force_archive: always build a real archive, even for a single file
  #   with format gz/bz2/xz (default: false - a single file with a
  #   compression-only format is gzip/bzip2/xz-compressed directly, not
  #   wrapped in a tar; format tar/zip always produce a real archive
  #   regardless of this flag, matching Ansible's own behavior)
  # - remove: delete the source path(s) after a successful archive
  #   (default: false)
  # - exclusion_patterns: comma-separated shell-glob patterns matched
  #   against each member's path relative to the archive root, excluded
  #   from the result
  # - exclude_path: comma-separated paths/globs removed from the *path:*
  #   list itself before archiving - narrower than its name suggests, and
  #   verified against a real community.general 11.2.1 install's actual
  #   archived-members output rather than assumed from the docs: it only
  #   drops an entry that exactly matches one of the top-level `path:`
  #   list items, not a file living inside a directory being archived (use
  #   exclusion_patterns: for that - it reaches into a directory's own
  #   contents, exclude_path: never does). The `expanded_paths:` result
  #   field stays unfiltered by this either way, matching Ansible's
  #   own observed output.
  # - mode / owner / group: applied to the resulting dest file
  #
  # - attributes: a chattr(1) flag string (e.g. "+i") applied to dest -
  #   verified against AnsibleModule's own
  #   `set_attributes_if_different` source, unconditional (no filesystem-
  #   support gate), fails the task on a real chattr error.
  # - seuser / serole / setype / selevel: SELinux file context, applied
  #   via chcon - matches Ansible's own confirmed no-op-when-
  #   SELinux-isn't-enabled behavior (`AnsibleModule.selinux_enabled()`,
  #   checked here via `/sys/fs/selinux/enforce`'s own existence, the
  #   same file `selinuxenabled(8)` tests) - see `#settle_dest_metadata`
  #   for the one part of this NOT live-verified (the chcon-invocation
  #   shape on an actually-SELinux-enabled host).
  #
  # Not implemented: unsafe_writes.
  #
  # All five formats are now built and read natively: Crystar for tar,
  # Compress::Gzip/Compress::Zip from Crystal's own standard library,
  # naqvis/xz.cr (a real liblzma C binding) for xz, and weirdbricks/bz2.cr
  # (a real libbz2 C binding, written for this project after a shard
  # search turned up nothing usable - the only prior bz2 shard,
  # jhbadger/Bzip, is itself a shell wrapper around `bzcat` with no writer,
  # not a real implementation) for bz2. This matches Ansible's own
  # archive module, which uses Python's tarfile/zipfile stdlib rather than
  # shelling out too - no format shells out anymore.
  #
  # Idempotency mirrors real community.general.archive's comparison
  # exactly (round 5466309 deekayen.log_mailer): the real module ALWAYS
  # rebuilds dest, having snapshotted the pre-rewrite destination's
  # checksums in __init__ (destination_checksums()), and afterwards
  # reports changed iff the rebuilt archive's checksum set differs from
  # that snapshot. For the tar formats that set is (member name, tar
  # header chksum) pairs - the header chksum covers mode/uid/gid/size/
  # mtime/typeflag/linkname but NOT member content, so an mtime-only
  # source change re-reports changed=True where the previous
  # content-digest comparison here stayed ok (exactly the warm-run
  # divergence: /var/log members get fresh mtimes between runs on a live
  # host while krikri saw identical contents). Single-file compress falls
  # back to a CRC of the decompressed stream (content-only,
  # mtime-insensitive) and zip compares (filename, CRC) - reproduced
  # here with content digests, which are behaviorally equivalent.
  # Verified live against ansible-playbook 2.19.11: an untouched rerun
  # reports changed=False (real is NOT always-rebuild-changed), a
  # touch -m-only rerun changed=True, a content append changed=True.
  class ArchivePlugin < BasePlugin
    def execute : PluginResult
      path_param = @params["path"]?
      dest = @params["dest"]?
      unless path_param
        return PluginResult.new(changed: false, failed: true, msg: "missing required argument: path")
      end

      format = @params["format"]? || "gz"
      unless %w[bz2 gz tar xz zip].includes?(format)
        return PluginResult.new(changed: false, failed: true, msg: "format must be one of bz2, gz, tar, xz, zip")
      end

      run(path_param, dest, format)
    end

    private def run(path_param : String, dest_param : String?, format : String) : PluginResult
      dest = dest_param ? expand_tilde(dest_param) : nil
      requested_paths = split_csv_values(path_param).map { |pth| expand_tilde(pth) }
      requested_excludes = param_list("exclude_path").map { |pth| expand_tilde(pth) }
      force_archive = true?(@params["force_archive"]?, default: false)
      remove = true?(@params["remove"]?, default: false)
      exclusion_patterns = param_list("exclusion_patterns")

      expanded_paths, missing = expand_paths(requested_paths)
      expanded_excludes, _ = expand_paths(requested_excludes)

      # exclude_path only removes entries that exactly match one of the
      # top-level expanded path: entries themselves - Ansible's own
      # `self.paths = set(self.expanded_paths) - set(self.expanded_exclude_paths)`,
      # verified against a real community.general 11.2.1 install's actual
      # archived-members output, not assumed from the docs (which read as
      # a general per-file exclusion). A file living *inside* a directory
      # being archived is NOT excludable this way - it still ends up in
      # the archive even when named exactly in exclude_path, since it was
      # never itself a top-level path: entry - only exclusion_patterns:
      # (already supported) reaches into a directory's own contents. The
      # returned `expanded_paths:` result field stays unfiltered either
      # way, matching Ansible's own observed output.
      candidate_paths = expanded_paths.reject { |path| expanded_excludes.includes?(path) }
      found_paths = candidate_paths.reject { |path| missing.includes?(path) }

      # Ansible fails when NOTHING survives the exclude_path subtraction -
      # `if not self.paths: module.fail_json(...)` - and note Ansible's
      # self.paths still CONTAINS missing (nonexistent) literal paths at
      # this point: expand_paths keeps those, so "no source paths were
      # found" fires only when the whole set was excluded (or was empty
      # to begin with, e.g. only unmatched globs), not when the sources
      # are merely absent on disk. A `path:` that rendered to "" is NOT
      # an empty set either: AnsibleModule's type='list' conversion is
      # `value.split(",")`, so "" becomes the one-element list [''] -
      # expand_paths keeps it as a nonexistent literal and the module
      # reports the absent (ok) result (round 1794627831,
      # abrararshad.mariadb_import's `path: "{{ ... }}"` with an empty
      # default).
      if candidate_paths.empty?
        return PluginResult.new(changed: false, failed: true,
          msg: "Error, no source paths were found",
          path: requested_paths.join(", "),
          expanded_paths: expanded_paths.join(", "),
          expanded_exclude_paths: expanded_excludes.join(", "))
      end

      return absent_result(dest, missing, expanded_paths, expanded_excludes) if found_paths.empty?

      single_compress = single_file_compress?(force_archive, format, candidate_paths, found_paths)
      must_archive = must_archive?(force_archive, requested_paths, candidate_paths)

      # Real archive's dest-defaulting (ansible-core community.general
      # source): dest is OPTIONAL. When omitted and the call is a
      # must-archive shape (force_archive, a glob among the paths, a
      # directory, or more than one path) the module FAILS with
      # 'Error, must specify "dest" when archiving multiple files or
      # trees'; otherwise the destination is derived as
      # `<first path>.<format>` (real: `self.destination = b'%s.%s' %
      # (self.paths[0], self.format)`). krikri previously demanded dest
      # unconditionally ("missing required argument: path and dest are
      # both required") - found live via modules_data.yml's gz
      # single-file probe, which Ansible runs fine with no dest.
      unless dest
        if must_archive
          return PluginResult.new(changed: false, failed: true,
            msg: "Error, must specify \"dest\" when archiving multiple files or trees")
        end
        dest = "#{candidate_paths[0]}.#{format}"
      end

      root = PluginHelpers::ArchivePaths.common_path(candidate_paths)

      # community.general.archive declares check_mode support and its
      # main() branches on it BEFORE any archive work: under --check dest
      # is never opened, no source is removed, and the reported change is
      # only "would the archive differ" (see #check_mode_result). krikri
      # used to write the archive (and chmod/unlink the sources) under
      # --check, which also left the follow-up run comparing against its
      # own output and reporting ok where Ansible reports changed.
      if true?(@params["_ansible_check_mode"]?)
        return check_mode_result(dest, must_archive, root, missing, expanded_paths, expanded_excludes)
      end

      members = single_compress ? found_paths : collect_members(found_paths, root, exclusion_patterns)

      build_and_finalize(dest, format, single_compress, root, members, found_paths, missing, expanded_paths, expanded_excludes, remove)
    end

    # AnsibleModule's type='list' conversion, verbatim: `value.split(",")`
    # with no stripping and no dropping of empty members. Keeping the
    # empty members matters beyond `path:` - `exclude_path: ""` really is
    # [''], and subtracting that from an equally empty `path:` leaves
    # Ansible with nothing, so it fails where a rejected-empty list would
    # have skipped the subtraction. (A literal YAML `path: []` reaches
    # here as the same comma-joined "", so it cannot be told apart from
    # `path: ""` - the wire form has no empty-list representation.)
    private def split_csv_values(value : String) : Array(String)
      value.split(",")
    end

    # A param absent from the call is [] in Ansible (its spec default is
    # None, then `module.params[key] or []`), distinct from a param that
    # was passed as the empty string.
    private def param_list(key : String) : Array(String)
      value = @params[key]?
      value ? split_csv_values(value) : [] of String
    end

    private def absent_result(dest : String?, missing : Array(String), expanded_paths : Array(String), expanded_exclude_paths : Array(String)) : PluginResult
      # Ansible's single result property dict, exit_json(**archive.result):
      # archived, dest, dest_state, changed, arcroot, missing,
      # expanded_paths, expanded_exclude_paths (absent keys skip).
      PluginResult.new(
        changed: false,
        failed: false,
        msg: "",
        dest: dest,
        dest_state: "absent",
        archived: [] of String,
        missing: missing,
        expanded_paths: expanded_paths,
        expanded_exclude_paths: expanded_exclude_paths,
        key_order: %w[archived dest dest_state changed arcroot missing expanded_paths expanded_exclude_paths]
      )
    end

    private def single_file_compress?(force_archive : Bool, format : String, candidate_paths : Array(String), found_paths : Array(String)) : Bool
      !force_archive && format != "tar" && format != "zip" &&
        candidate_paths.size == 1 && found_paths.size == 1 && !Dir.exists?(found_paths[0])
    end

    private def must_archive?(force_archive : Bool, requested_paths : Array(String), candidate_paths : Array(String)) : Bool
      force_archive ||
        requested_paths.any? { |pth| pth.includes?('*') || pth.includes?('?') } ||
        (candidate_paths.size > 0 && Dir.exists?(candidate_paths[0])) ||
        candidate_paths.size > 1
    end

    # Expands each requested path: a shell-glob (contains * or ?) that
    # matches nothing silently contributes nothing (not "missing"); a
    # literal path that doesn't exist is kept in the expanded list but
    # also recorded as missing - matching Ansible's expand_paths.
    private def expand_paths(requested : Array(String)) : {Array(String), Array(String)}
      expanded = [] of String
      missing = [] of String

      requested.each do |pattern|
        if pattern.includes?('*') || pattern.includes?('?')
          expanded.concat(Dir.glob(pattern).select { |match| File.exists?(match) || File.symlink?(match) }.sort!)
        else
          expanded << pattern
          missing << pattern unless File.exists?(pattern) || File.symlink?(pattern)
        end
      end

      {expanded, missing}
    end

    # Walks each found path (recursively, if it's a directory) collecting
    # every member's absolute path. A requested directory's own entry is
    # NOT included, only its descendants - verified against
    # community.general's actual archive.py source (add_targets() calls
    # os.walk(target) and adds every directory_name/file_name found
    # inside, but never target itself; a requested FILE, which has no
    # descendants to walk, is added directly). This is the exact member
    # list used both for the JSON result's `archived` field and for
    # actually building the archive.
    # Each member's `File::Info` (follow_symlinks: false, matching how
    # the archive itself treats members) is captured once here rather
    # than re-stat'd later when building the archive - collect_members
    # already has to stat every entry to know whether to recurse into it,
    # so a separate stat call per member later (tar_header_for's original
    # approach) is pure waste. Found by benchmarking: this alone roughly
    # halved the gap between native and shell-`tar` for a 2,000-file tree.
    @info_cache = Hash(String, File::Info).new

    private def info_for(path : String) : File::Info
      @info_cache.fetch(path) { @info_cache[path] = File.info(path, follow_symlinks: false) }
    end

    private def collect_members(found_paths : Array(String), root : String, exclusion_patterns : Array(String)) : Array(String)
      members = [] of String

      found_paths.each do |path|
        info = info_for(path)
        if info.directory? && !info.symlink?
          walk(path, members)
        else
          members << path
        end
      end

      return members if exclusion_patterns.empty?

      # Matched against the basename, like tar's own --exclude behavior
      # for a slash-free pattern (verified: `tar --exclude="*skip*"`
      # excludes by path component, not by requiring "*" to cross "/").
      members.reject do |member|
        basename = File.basename(member)
        exclusion_patterns.any? { |pattern| File.match?(pattern, basename) }
      end
    end

    private def walk(dir : String, members : Array(String)) : Nil
      Dir.each_child(dir) do |child|
        child_path = File.join(dir, child)
        members << child_path
        info = info_for(child_path)
        walk(child_path, members) if info.directory? && !info.symlink?
      end
    rescue File::Error
      # Permission denied, etc. - skip this directory rather than failing
      # the whole archive.
    end

    private def build_and_finalize(
      dest : String,
      format : String,
      single_compress : Bool,
      root : String,
      members : Array(String),
      found_paths : Array(String),
      missing : Array(String),
      expanded_paths : Array(String),
      expanded_exclude_paths : Array(String),
      remove : Bool,
    ) : PluginResult
      tmp_dest = "#{dest}.krikri-playbook-tmp-#{Random::Secure.hex(6)}"

      build_result = if single_compress
                       build_compress(found_paths[0], format, tmp_dest, File.basename(dest))
                     else
                       build_archive(root, members, format, tmp_dest)
                     end

      unless build_result
        File.delete?(tmp_dest)
        return PluginResult.new(changed: false, failed: true, msg: "failed to build archive")
      end

      if error = tar_overwrite_guard(dest, format, single_compress, tmp_dest)
        return error
      end

      replace = replace_dest(dest, format, single_compress, tmp_dest, single_compress ? found_paths[0]? : nil)
      if failure = replace[:failure]
        return failure
      end
      changed = replace[:changed]

      remove_sources(found_paths) if remove

      dest_state = missing.empty? ? (single_compress ? "compress" : "archive") : "incomplete"
      failure, attributes_changed = settle_dest_metadata(dest, check_mode: false)
      return failure if failure
      changed = true if attributes_changed

      archived = single_compress ? found_paths : members
      stat_fields = dest_stat_fields(dest)

      # Ansible's registered archive result runs archived, dest, dest_state,
      # changed, arcroot, missing, expanded_paths, expanded_exclude_paths,
      # then add_path_info's uid/gid/owner/group/mode/state/size -
      # live-verified vs 2.19.11 via `{{ r | to_json }}` for both the
      # create and the already-archived rerun (check mode drops the stat
      # block; the same order list covers it since absent keys skip).
      PluginResult.new(
        changed: changed,
        failed: false,
        msg: "",
        dest: dest,
        dest_state: dest_state,
        archived: archived,
        missing: missing,
        expanded_paths: expanded_paths,
        expanded_exclude_paths: expanded_exclude_paths,
        arcroot: root,
        size: stat_fields[:size],
        uid: stat_fields[:uid],
        gid: stat_fields[:gid],
        owner: stat_fields[:owner],
        group: stat_fields[:group],
        mode: stat_fields[:mode],
        state: stat_fields[:state],
        key_order: %w[archived dest dest_state changed arcroot missing expanded_paths expanded_exclude_paths uid gid owner group mode state secontext size]
      )
    end

    # --check's result - the STATE_ABSENT destination_state and empty
    # `archived` community.general.archive's main() leaves behind when it
    # skips add_single_target/add_targets entirely. `changed` is "an
    # archive would be written" (must_archive always, otherwise only a
    # missing dest) OR'd with update_permissions' pending metadata
    # differences, which still run in check mode. Live-verified against
    # ansible-playbook 2.21.6 for all three shapes: an existing correct
    # archive reports ok, an existing dest with a differing mode:/group:
    # reports changed, and a missing dest reports changed - none of them
    # touching dest.
    private def check_mode_result(
      dest : String,
      must_archive : Bool,
      root : String,
      missing : Array(String),
      expanded_paths : Array(String),
      expanded_exclude_paths : Array(String),
    ) : PluginResult
      changed = must_archive || !File.exists?(dest)
      changed = true if File.exists?(dest) && (dest_attributes_pending?(dest) || !pending_secontext_change(dest).nil?)

      result = PluginResult.new(
        changed: changed,
        failed: false,
        msg: "",
        dest: dest,
        dest_state: "absent",
        archived: [] of String,
        missing: missing,
        expanded_paths: expanded_paths,
        expanded_exclude_paths: expanded_exclude_paths,
        arcroot: root,
        key_order: %w[archived dest dest_state changed arcroot missing expanded_paths expanded_exclude_paths uid gid owner group mode state secontext size]
      )
      attach_dest_stat(result, dest)
      result
    end

    # exit_json's add_path_info stats the result's dest whenever it exists
    # (basic.py reads `kwargs['path']`, falling back to `dest`) - the
    # check-mode result carries that block too, for the dest as it is
    # BEFORE any change.
    private def attach_dest_stat(result : PluginResult, dest : String) : Nil
      return unless native_stat(dest, false)

      fields = dest_stat_fields(dest)
      result.extra["uid"] = JSON::Any.new(fields[:uid])
      result.extra["gid"] = JSON::Any.new(fields[:gid])
      result.extra["owner"] = JSON::Any.new(fields[:owner])
      result.extra["group"] = JSON::Any.new(fields[:group])
      result.extra["mode"] = JSON::Any.new(fields[:mode])
      result.extra["state"] = JSON::Any.new(fields[:state])
      result.extra["size"] = JSON::Any.new(fields[:size])
    end

    # The dest's own metadata pass: the SELinux context, then owner/group/
    # mode/attributes - basic.py's set_fs_attributes_if_different order.
    # Real ASSIGNS that call's return back over archive.changed, so a task
    # whose only difference is the requested metadata reports changed even
    # when the archive itself is identical, under --check too (where the
    # comparison runs but nothing is applied).
    private def settle_dest_metadata(dest : String, check_mode : Bool) : {PluginResult?, Bool}
      changed = false

      if pending = pending_secontext_change(dest)
        changed = true
        unless check_mode
          current, desired = pending
          if err = set_selinux_context(dest, desired)
            return {selinux_context_failure(dest, err, current, desired, secontext_input_was), false}
          end
        end
      end

      if dest_attributes_pending?(dest)
        changed = true
        unless check_mode
          apply_dest_attributes(dest)
          if error = apply_attributes(dest)
            return {error, false}
          end
        end
      end

      {nil, changed}
    end

    # basic.py's set_fs_attributes_if_different comparison side: whether
    # any requested owner:/group:/mode:/attributes: still differs from
    # dest. Reads only, so check mode can report it without applying.
    private def dest_attributes_pending?(dest : String) : Bool
      stat = native_stat(dest, false)
      return false unless stat

      if owner = @params["owner"]?
        return true if stat["uid"].as_i64 != resolve_owner_uid(owner).to_i64
      end
      if group = @params["group"]?
        return true if stat["gid"].as_i64 != resolve_group_gid(group).to_i64
      end
      if mode = @params["mode"]?
        current_bits = stat["mode"].as_s.to_i(8)
        target_bits = mode =~ /\A0?[0-7]{1,4}\z/ ? mode.to_i(8) : resolve_symbolic_mode(current_bits, mode)
        return true if current_bits != target_bits
      end

      attr_changed?(dest)
    end

    private def build_compress(source : String, format : String, tmp_dest : String, dest_basename : String) : Bool
      case format
      when "bz2"
        File.open(tmp_dest, "w") do |file|
          Compress::BZ2::Writer.open(file) do |bz2|
            File.open(source) { |src| IO.copy(src, bz2) }
          end
        end
        true
      when "xz"
        File.open(tmp_dest, "w") do |file|
          Compress::XZ::Writer.open(file) do |xzio|
            File.open(source) { |src| IO.copy(src, xzio) }
          end
        end
        true
      else
        File.open(tmp_dest, "w") do |file|
          Compress::Gzip::Writer.open(file, level: Compress::Gzip::BEST_COMPRESSION) do |gzio|
            # Python's gzip.open(<dest>, "wb") names the stream after the
            # DESTINATION file it was handed, so real's dest carries that
            # basename in its FNAME header field - and therefore has a
            # different, observable size (stat/gzip -l) than a header-less
            # stream. The level is Python's own gzip default (9).
            gzio.header.name = dest_basename
            File.open(source) { |src| IO.copy(src, gzio) }
          end
        end
        # Crystal's gzip header hardcodes the XFL byte to 0; Python writes
        # 2 at level 9 (RFC 1952: 2 = maximum compression). The remaining
        # header differences are then only the MTIME stamp, which real
        # itself writes from the wall clock and rewrites on every run.
        File.open(tmp_dest, "r+") do |file|
          file.seek(8)
          file.write_byte(2_u8)
        end
        true
      end
    rescue
      false
    end

    # Adds every already-walked, already-exclusion-filtered `members` entry
    # individually (not letting tar/zip recurse into a directory member on
    # their own - each entry, files and directories alike, is already
    # listed explicitly by `collect_members`, so recursing too would
    # double-include children).
    private def build_archive(root : String, members : Array(String), format : String, tmp_dest : String) : Bool
      relative_members = members.map { |member| member.starts_with?(root) ? member[root.size..-1] : member }
      return false if relative_members.empty?

      case format
      when "zip"
        build_zip(root, members, relative_members, tmp_dest)
      else
        build_tar(root, members, relative_members, tmp_dest, format)
      end
    end

    private def build_tar(root : String, members : Array(String), relative_members : Array(String), tmp_dest : String, format : String) : Bool
      File.open(tmp_dest, "w") do |file|
        case format
        when "gz"
          Compress::Gzip::Writer.open(file) { |gzio| write_tar_entries(gzio, root, members, relative_members) }
        when "xz"
          Compress::XZ::Writer.open(file) { |xzio| write_tar_entries(xzio, root, members, relative_members) }
        when "bz2"
          Compress::BZ2::Writer.open(file) { |bz2| write_tar_entries(bz2, root, members, relative_members) }
        else
          write_tar_entries(file, root, members, relative_members)
        end
      end
      true
    rescue
      false
    end

    private def write_tar_entries(io : IO, root : String, members : Array(String), relative_members : Array(String)) : Nil
      Crystar::Writer.open(io) do |tar|
        members.each_with_index do |member, i|
          info = info_for(member)
          tar.write_header(tar_header_for(info, relative_members[i], member))
          if !info.directory? && !info.symlink?
            File.open(member) { |src| tar.write(src.gets_to_end.to_slice) }
          end
        end
      end
    end

    # uid/gid -> name lookups are a real syscall/NSS round trip each - a
    # tree of thousands of files almost always shares the same handful of
    # owners, so resolving each unique id only once (instead of once per
    # member) is the difference between a fast archive build and a slow
    # one. Found by benchmarking: a naive per-member lookup made this
    # *slower* than the previous shell-based `tar` for a 2,000-file tree.
    @uname_cache = Hash(Int32, String).new
    @gname_cache = Hash(Int32, String).new

    private def uname_for(uid : Int32) : String
      @uname_cache.fetch(uid) { @uname_cache[uid] = System::User.find_by?(id: uid.to_s).try(&.username) || "" }
    end

    private def gname_for(gid : Int32) : String
      @gname_cache.fetch(gid) { @gname_cache[gid] = System::Group.find_by?(id: gid.to_s).try(&.name) || "" }
    end

    # A symlink member (e.g. robertdebock.backup's own default /var/spool
    # target - Debian's /var/spool/mail -> ../mail) previously hit
    # `File.open(member)` (which, like Ansible's own os.stat-based
    # walk, follows symlinks) trying to read it as a plain file - for a
    # symlink pointing at a DIRECTORY, that raises, and the single
    # top-level `rescue => false` around the whole archive build turned
    # one bad member into a total build failure instead of
    # Ansible's own per-member error tolerance (community.general.
    # archive.py's `Archive#add` catches per-path exceptions and keeps
    # going). Emit a real SYMLINK tar entry instead (matching Python's
    # own tarfile.add default `dereference=False`) - no content to
    # write, just the resolved link target.
    private def tar_header_for(info : File::Info, archive_name : String, member : String) : Crystar::Header
      uid = info.owner_id.to_i32? || 0
      gid = info.group_id.to_i32? || 0

      h = Crystar::Header.new(
        name: archive_name,
        mode: info.permissions.value.to_i64,
        mod_time: info.modification_time,
        uid: uid,
        gid: gid,
        uname: uname_for(uid),
        gname: gname_for(gid),
      )

      if info.symlink?
        h.flag = Crystar::SYMLINK.ord.to_u8
        h.link_name = (File.readlink(member) rescue "")
      elsif info.directory?
        h.flag = Crystar::DIR.ord.to_u8
        h.name += "/" unless h.name.ends_with?('/')
      else
        h.flag = Crystar::REG.ord.to_u8
        h.size = info.size
      end

      h
    end

    private def build_zip(root : String, members : Array(String), relative_members : Array(String), tmp_dest : String) : Bool
      Compress::Zip::Writer.open(tmp_dest) do |zip|
        members.each_with_index do |member, i|
          info = info_for(member)
          if info.directory? && !info.symlink?
            zip.add_dir(relative_members[i])
          elsif info.symlink?
            # Crystal's stdlib Compress::Zip::Writer has no notion of a
            # Unix symlink entry (no external file attributes API) -
            # unlike Ansible's own Python zipfile, which stores a
            # proper symlink entry. Reading the symlink as a plain file
            # (the previous behavior) crashes outright for one pointing
            # at a directory (e.g. Debian's default /var/spool/mail ->
            # ../mail, hit benchmarking robertdebock.backup's own
            # default `/var/spool` archive target), taking down the
            # whole archive build via the one top-level `rescue` below
            # instead of Ansible's own per-member error tolerance.
            # Skip the member (documented format-capability gap) rather
            # than crash or silently embed a wrong regular-file entry.
          else
            zip.add(relative_members[i]) { |io| File.open(member) { |src| IO.copy(src, io) } }
          end
        end
      end
      true
    rescue
      false
    end

    # A content+membership signature for `path`, used to decide whether a
    # freshly-built archive differs from what's already at dest.
    private def signature(path : String, format : String, single_compress : Bool) : String?
      return nil unless File.exists?(path)

      if single_compress
        single_compress_signature(path, format)
      elsif format == "zip"
        zip_signature(path)
      else
        tar_signature(path, format)
      end
    rescue
      nil
    end

    private def single_compress_signature(path : String, format : String) : String?
      case format
      when "bz2"
        digest = OpenSSL::Digest.new("MD5")
        File.open(path) do |file|
          Compress::BZ2::Reader.open(file) { |bz2| digest.update(bz2.gets_to_end) }
        end
        digest.final.hexstring
      when "xz"
        digest = OpenSSL::Digest.new("MD5")
        File.open(path) do |file|
          Compress::XZ::Reader.open(file) { |xzio| digest.update(xzio.gets_to_end) }
        end
        digest.final.hexstring
      else
        digest = OpenSSL::Digest.new("MD5")
        File.open(path) do |file|
          Compress::Gzip::Reader.open(file) { |gzio| digest.update(gzio.gets_to_end) }
        end
        digest.final.hexstring
      end
    end

    private def zip_signature(path : String) : String
      names = [] of String
      digest = OpenSSL::Digest.new("MD5")

      Compress::Zip::Reader.open(path) do |zip|
        zip.each_entry do |entry|
          names << entry.filename
          digest.update(entry.io.gets_to_end) unless entry.dir?
        end
      end

      "#{names.sort!.join("\n")}|#{digest.final.hexstring}"
    end

    # Real archive.py compares {(member name, tar header chksum)} sets
    # (TarArchive._get_checksums) - the header chksum is computed over the
    # header fields (mode/uid/gid/size/mtime/typeflag/linkname/uname/
    # gname), never the member bytes, so this fingerprints the parsed
    # per-member metadata instead of hashing content: the changed
    # predicate is equivalent, and unlike comparing stored chksum
    # integers it is engine-independent (the same header fields produce
    # the same fingerprint however the tar was written). A set, like
    # real's - duplicate member names collapse.
    private def tar_signature(path : String, format : String) : String
      fingerprints = Set(String).new

      File.open(path) do |file|
        case format
        when "gz"
          Compress::Gzip::Reader.open(file) { |gzio| read_tar_member_fingerprints(gzio, fingerprints) }
        when "xz"
          Compress::XZ::Reader.open(file) { |xzio| read_tar_member_fingerprints(xzio, fingerprints) }
        when "bz2"
          Compress::BZ2::Reader.open(file) { |bz2| read_tar_member_fingerprints(bz2, fingerprints) }
        else
          read_tar_member_fingerprints(file, fingerprints)
        end
      end

      fingerprints.to_a.sort!.join("\n")
    end

    private def read_tar_member_fingerprints(io : IO, fingerprints : Set(String)) : Nil
      Crystar::Reader.open(io) do |tar|
        tar.each_entry do |header|
          # h.mod_time is whatever the archive itself records - seconds
          # for the ustar output Crystar prefers writing, sub-second for
          # a PAX-written dest. That matches real's own comparison
          # granularity: its (name, chksum) set reads the ustar header's
          # second-truncated mtime field, while the float-precision mtime
          # PAX record Python also writes is a separate pseudo-member
          # getmembers() never returns - live-verified against
          # ansible-playbook 2.19.11 that a same-second, same-size,
          # content-only rewrite reports changed=false there.
          fingerprints << [header.name, header.mode, header.uid, header.gid, header.size, header.mod_time,
                           header.flag, header.link_name, header.uname, header.gname].join("\u{1}")
        end
      end
    end

    private def valid_tar?(path : String) : Bool
      # Python's tarfile (what the Ansible module reads the existing dest
      # with) requires the ustar magic at offset 257 and rejects
      # anything else as ReadError - which for format=tar becomes the
      # module-failing fallback. Crystal's Crystar instead treats a
      # short/garbage file as an empty archive, so mirror tarfile's own
      # header check rather than "did Crystar raise".
      return false if File.size(path) < 512
      magic = Bytes.new(6)
      File.open(path, "r") do |file|
        file.seek(257)
        file.read_fully?(magic)
      end
      magic[0, 5] == "ustar".to_slice
    rescue
      false
    end

    private def remove_sources(found_paths : Array(String)) : Nil
      found_paths.each { |path| FileUtils.rm_rf(path) }
    end

    private def tar_overwrite_guard(dest : String, format : String, single_compress : Bool, tmp_dest : String) : PluginResult?
      # Real community.general.archive overwrites an existing dest that
      # is not a valid archive for gz/bz2/xz/zip (its dest-checksums
      # fallback yields an empty set, so the rewrite reports
      # changed=True) - but with format=tar the same fallback calls
      # _open_compressed_file with "tar", which fail_json's with
      # "tar is not a valid format". Confirmed against
      # ansible-playbook via the podman-diff archive cases (B6): an
      # existing plain-text dest + format=tar fails changed=False on
      # the real side, every other format overwrites changed=True.
      # An unreadable dest never reaches this check on the real side:
      # destination_checksums() gives up (os.access R_OK) and the module
      # goes straight to the rewrite, which is what fails there instead
      # (live-verified: a mode-0000 tar dest reports the write's own
      # permission error, not "tar is not a valid format").
      if format == "tar" && !single_compress && File.exists?(dest) && File.readable?(dest) && !valid_tar?(dest)
        File.delete?(tmp_dest)
        return PluginResult.new(changed: false, failed: true, msg: "tar is not a valid format")
      end
      nil
    end

    # Real archive.py ALWAYS rewrites dest (add_targets/add_single_target
    # open it for writing unconditionally) and only afterwards decides
    # changed by comparing the pre-rewrite snapshot against the rebuilt
    # archive (is_different_from_original) - so dest gets replaced even
    # on an unchanged rerun. An existing-but-unreadable dest has no
    # checksum set on the real side (destination_checksums() returns
    # None when os.access R_OK fails) and falls back to a plain size
    # comparison (original_size != destination_size()).
    private def replace_dest(dest : String, format : String, single_compress : Bool, tmp_dest : String, source_path : String? = nil) : {changed: Bool, failure: PluginResult?}
      new_signature = signature(tmp_dest, format, single_compress)
      changed =
        if File.exists?(dest) && !File.readable?(dest)
          File.size(dest) != File.size(tmp_dest)
        else
          signature(dest, format, single_compress) != new_signature
        end

      # Real archive.py opens dest for writing and truncates it IN PLACE -
      # there is no atomic_move anywhere in community.general's archive -
      # so an existing dest keeps its inode: its owner/group/mode and its
      # SELinux context (including a context a previous `setype:` set)
      # all survive the rewrite. Renaming the temp over dest gave dest a
      # fresh inode instead, resetting the context to the creating
      # process's and making every following `setype:`-equal run report
      # changed forever (issue #912). A dest that does not exist yet is
      # created at open(2)'s 0666 & ~umask with this process's own
      # context - the same file real's tarfile/zipfile call creates.
      begin
        File.open(tmp_dest, "r") do |source|
          File.open(dest, "w") { |target| IO.copy(source, target) }
        end
      rescue ex : File::Error
        File.delete?(tmp_dest)
        return {changed: false, failure: archive_write_failure(dest, ex, single_compress, source_path)}
      end
      File.delete(tmp_dest)
      {changed: changed, failure: nil}
    end

    # The failure real's own rewrite produces when dest cannot be opened
    # for writing (live-verified vs ansible-playbook 2.21.6 as a non-root
    # user against a mode-0000 dest): a single-file compression
    # (gz/bz2/xz) goes through add_single_target's try/except and reports
    # "Unable to write to compressed file: <err>", while tar/zip go
    # through add_targets' self.open() OUTSIDE its try and crash with the
    # bare OSError text. Both name the destination as a str path (real
    # only uses the b'' bytes repr for a dest it derived itself).
    private def archive_write_failure(dest : String, ex : File::Error, single_compress : Bool, source_path : String?) : PluginResult
      errno = ex.os_error.try(&.value)
      detail = errno ? "[Errno #{errno}] #{String.new(LibC.strerror(errno))}: '#{dest}'" : ex.message.to_s
      unless single_compress
        # tar/zip's add_targets calls self.open() OUTSIDE its try, so the
        # PermissionError escapes as a module crash: the fatal dump's msg
        # carries the whole "Task failed: Module failed: <OSError>" chain
        # and no dest/path keys at all.
        return PluginResult.new(changed: false, failed: true,
          msg: "Task failed: Module failed: #{detail}", _ansible_error_detail: detail)
      end

      failure = PluginResult.new(changed: false, failed: true,
        msg: "Unable to write to compressed file: #{detail}", dest: dest)
      # add_single_target's fail_json is called with path=<the source file>
      # and _return_formatted/#add_path_info then appends THAT path's stat
      # block (live-verified: path=/etc/hostname, its uid/gid/mode/size/
      # secontext, while dest is the archive).
      if source = source_path
        add_path_info(failure, source)
        failure.extra["path"] = JSON::Any.new(source)
      end
      failure
    end

    private def apply_dest_attributes(dest : String) : Nil
      # A present owner:/group: value (explicit empty string included)
      # is always resolved - and an unresolvable name fails the task
      # like Ansible's basic.py (round900811 kilip.chezmoi) -
      # instead of silently skipping the chown whenever the lookup came
      # back empty.
      if owner = @params["owner"]?
        File.chown(dest, uid: resolve_owner_uid(owner), gid: -1)
      end
      if group = @params["group"]?
        File.chown(dest, uid: -1, gid: resolve_group_gid(group))
      end
      if mode = @params["mode"]?
        if permissions = mode.to_i?(8)
          File.chmod(dest, permissions)
        end
      end
    rescue File::Error
      # A chmod/chown failure (e.g. not running as root/owner) shouldn't
      # fail the whole task - matches the previous shell implementation's
      # behavior of not checking these commands' exit codes either.
    end

    # `attributes:` - a chattr(1) flag string (e.g. "+i" for immutable),
    # applied to *dest* - verified against AnsibleModule's own
    # `set_attributes_if_different` source: unconditional (no filesystem-
    # support gate the way SELinux context has), fails the task with
    # "chattr failed" if the chattr command itself errors, matched
    # exactly rather than silently swallowed the way chmod/chown above
    # are (that swallowing is this module's OWN documented convention,
    # not something Ansible does for chattr). A host with no chattr
    # installed reports ok (see BasePlugin#chattr_binary).
    private def apply_attributes(dest : String) : PluginResult?
      # chattr only runs when the flags actually differ (or the request is
      # '-'-prefixed), exactly like basic.py's set_attributes_if_different -
      # re-running chattr on an already-set immutable dest fails EPERM on
      # the real side too, which is why it never does.
      parsed = attr_args
      return nil unless parsed
      return nil unless attr_changed?(dest)
      chattr = chattr_binary || return nil

      mod, flags = parsed
      result = remote_exec("#{shell_single_quote(chattr)} #{mod}#{shell_single_quote(flags)} #{shell_single_quote(dest)}")
      if result[:exit_code] != 0 || !result[:stderr].empty?
        return PluginResult.new(changed: false, failed: true, msg: "chattr failed: #{result[:stdout]}#{result[:stderr]}")
      end

      nil
    end

    # The dest's own stat block, which exit_json's add_path_info appends
    # for the result's `dest` (basic.py falls back from `path` to `dest`).
    # Read after the metadata pass so it reflects what the task left
    # behind.
    private def dest_stat_fields(dest : String) : NamedTuple(size: Int64, uid: Int64, gid: Int64, owner: String, group: String, mode: String, state: String)
      stat_hash = native_stat(dest, false)

      if stat_hash
        uid = stat_hash["uid"].as_i64
        gid = stat_hash["gid"].as_i64
        {
          size:  stat_hash["size"].as_i64,
          uid:   uid,
          gid:   gid,
          owner: stat_hash["pw_name"].as_s,
          group: stat_hash["gr_name"].as_s,
          mode:  stat_hash["mode"].as_s,
          state: "file",
        }
      else
        {size: 0_i64, uid: 0_i64, gid: 0_i64, owner: "", group: "", mode: "", state: "absent"}
      end
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::ArchivePlugin.new(config)
plugin.run
