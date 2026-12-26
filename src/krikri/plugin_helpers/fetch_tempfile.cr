require "./script_remote_staging"
require "../needle_lookup"

module Krikri
  module PluginHelpers
    # FetchTempfile - the staged-download tempfile ansible's fetch_file
    # (ansible/module_utils/urls.py) creates:
    #
    #   tempfile.NamedTemporaryFile(dir=module.tmpdir, prefix=file_prefix,
    #                               suffix=file_ext, delete=False)
    #
    # with prefix/suffix from _split_multiext(basename(url), count=2) and
    # the 8-character middle drawn from Python tempfile's
    # _RandomNameSequence charset (lowercase digits and underscore). The
    # staged name is not cosmetic: dnf echoes the file back in its own
    # error text, so issue #818 surfaced ansible's
    # "Public key for epel-release-latest-9.noarch<rand8>.rpm is not
    # installed" against an opaque ".krikri-playbook-rpm-<rand8>.rpm"
    # from a prefix of krikri's own invention. Own file so a spec can
    # require it directly (same shape as MultiextSplit).
    #
    # The directory matters just as much (issue #3557): fetch_file
    # stages under the module tmpdir
    # (`~/.ansible/tmp/ansible-tmp-<time>-<pid>-<rand48>`), and apt's
    # `deb:` failure message quotes the staged path verbatim
    # (`dpkg ... -i <path> failed`). Staging in Dir.tempdir leaked a
    # `/tmp/...` path krikri-role-tester's masks never collapsed, while
    # ansible's side reduced to `<TMP>` - so `module_tmpdir` below
    # recreates ansible's module tmpdir shape for the fetch_file
    # callers, and `cleanup_module_tmpdir` removes it once the staged
    # file is gone (ansible's executor deletes the whole module tmpdir
    # at task end).
    module FetchTempfile
      # The underscore counts: Python's _RandomNameSequence includes it,
      # and krikri-role-tester's rpm-download-tmp mask normalizes exactly
      # this 8-character middle from that charset.
      CHARSET = "abcdefghijklmnopqrstuvwxyz0123456789_"

      # Creates the file (O_EXCL/0600, like Python's mkstemp underneath)
      # in `dir` and returns the path. Retries on a collided name;
      # raises when the directory itself is unusable.
      def self.create(stem : String, ext : String, dir : String = Dir.tempdir) : String
        10.times do
          rand_part = String.build(8) do |builder|
            8.times { builder << CHARSET[Random.rand(CHARSET.size)] }
          end
          candidate = File.join(dir, "#{stem}#{rand_part}#{ext}")
          fd = LibC.open(candidate, LibC::O_WRONLY | LibC::O_CREAT | LibC::O_EXCL, 0o600)
          next if fd == -1 # typically EEXIST - retry on a fresh name
          LibC.close(fd)
          return candidate
        end
        raise "could not create a unique temp file for #{stem}#{ext} in #{dir}"
      end

      # ansible's module tmpdir for one module invocation:
      # `<remote_tmp>/ansible-tmp-<time>-<pid>-<rand48>` (created 0700 by
      # the shell plugin on the target; here the plugin process's own
      # `~/.ansible/tmp`). The shared ScriptRemoteStaging.tmp_dir_name
      # owns the name shape.
      def self.module_tmpdir : String
        tmpdir = NeedleLookup.expand_user(File.join("~/.ansible/tmp", ScriptRemoteStaging.tmp_dir_name))
        Dir.mkdir_p(tmpdir, mode: 0o700)
        tmpdir
      end

      # Best-effort removal of a module_tmpdir once its staged file is
      # deleted (Dir.delete only succeeds on an empty directory, so a
      # leftover file keeps the dir rather than failing the task).
      def self.cleanup_module_tmpdir(path : String) : Nil
        Dir.delete(path) if File.basename(path).starts_with?("ansible-tmp-")
      rescue File::Error | IO::Error | ArgumentError
        nil
      end
    end
  end
end
