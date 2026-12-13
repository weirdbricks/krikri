require "../minitest_helper"
require "../../src/krikri/plugin_helpers/synchronize_rsync"

# Unit specs for the synchronize (ansible.posix) rsync-invocation core:
# argv construction behavior matched to Ansible.posix's
# the Ansible module, and the itemize-changes protocol its
# changed detection rides on. The integration specs
# (test/integration/synchronize_test.cr) exercise the same code against a
# real rsync; these pin the flag algebra without needing the binary.
describe Krikri::SynchronizeRsync do
  describe "build_argv" do
    it "matches the Ansible module's default flag set (delay-updates -F, compress, archive)" do
      argv = Krikri::SynchronizeRsync.build_argv("/a", "/b", Hash(String, String).new)
      argv.must_equal([
        "rsync", "--delay-updates", "-F", "--compress", "--archive",
        "--out-format=<<CHANGED>>%i %n%L", "/a", "/b",
      ])
    end

    it "suppresses compress/delay-updates when explicitly false" do
      argv = Krikri::SynchronizeRsync.build_argv("/a", "/b", {
        "compress"      => "false",
        "delay_updates" => "no",
      })
      argv.wont_include("--compress")
      argv.wont_include("--delay-updates")
    end

    it "adds --no-X for toggles explicitly turned off under a default-on archive" do
      argv = Krikri::SynchronizeRsync.build_argv("/a", "/b", {
        "recursive" => "false",
        "times"     => "no",
        "group"     => "0",
      })
      argv.must_include("--no-recursive")
      argv.must_include("--no-times")
      argv.must_include("--no-group")
      argv.wont_include("--no-perms")
      argv.wont_include("--recursive")
    end

    it "uses individual flags instead of --archive when archive is false" do
      argv = Krikri::SynchronizeRsync.build_argv("/a", "/b", {
        "archive"   => "false",
        "recursive" => "yes",
        "links"     => "yes",
      })
      argv.must_include("--recursive")
      argv.must_include("--links")
      argv.wont_include("--archive")
      argv.wont_include("--perms")
    end

    it "maps the documented flag spellings" do
      argv = Krikri::SynchronizeRsync.build_argv("/a", "/b", {
        "delete"        => "true",
        "existing_only" => "true",
        "checksum"      => "true",
        "copy_links"    => "true",
        "dirs"          => "true",
        "partial"       => "true",
      })
      argv.must_include("--delete-after")
      argv.must_include("--existing")
      argv.must_include("--checksum")
      argv.must_include("--copy-links")
      argv.must_include("--dirs")
      argv.must_include("--partial")
    end

    it "adds --timeout for rsync_timeout and --rsync-path for rsync_path" do
      argv = Krikri::SynchronizeRsync.build_argv("/a", "/b", {
        "rsync_timeout" => "30",
        "rsync_path"    => "sudo rsync",
      })
      argv.must_include("--timeout=30")
      argv.must_include("--rsync-path=sudo rsync")
    end

    it "adds no --timeout when rsync_timeout is absent or zero" do
      argv = Krikri::SynchronizeRsync.build_argv("/a", "/b", {"rsync_timeout" => "0"})
      argv.none? { |arg| arg.starts_with?("--timeout") }.must_equal(true)
    end

    it "appends raw rsync_opts (JSON array or comma-separated forms)" do
      json_form = Krikri::SynchronizeRsync.build_argv("/a", "/b", {
        "rsync_opts" => %(["--no-motd", "--exclude=.git"]).to_json,
      })
      json_form.must_include("--no-motd")
      json_form.must_include("--exclude=.git")

      csv_form = Krikri::SynchronizeRsync.build_argv("/a", "/b", {
        "rsync_opts" => "--exclude=foo, --exclude=bar",
      })
      csv_form.must_include("--exclude=foo")
      csv_form.must_include("--exclude=bar")
    end

    it "adds -H -vv and absolute --link-dest for link_dest" do
      argv = Krikri::SynchronizeRsync.build_argv("/a", "/b", {
        "link_dest" => %(["/snap/shot"]).to_json,
      })
      argv.must_include("-H")
      argv.must_include("-vv")
      argv.must_include("--link-dest=/snap/shot")
    end

    it "builds --rsh with the Ansible module's ssh options for remote paths" do
      argv = Krikri::SynchronizeRsync.build_argv("/local", "root@web:/remote", {
        "dest_port" => "2222",
      }, private_key: "/id_ed25519", dest_port: 2222)
      rsh = argv.find! { |arg| arg.starts_with?("--rsh=") }
      rsh.must_include("ssh -S none")
      rsh.must_include("-i /id_ed25519")
      rsh.must_include("-o Port=2222")
      rsh.must_include("-o StrictHostKeyChecking=no")
      rsh.must_include("-o UserKnownHostsFile=/dev/null")
    end

    # The module resolves its ssh through get_bin_path('ssh',
    # required=True), so real's reported cmd carries the absolute path
    # (/usr/bin/ssh), never the bare name a shell would have to look up.
    it "names the get_bin_path-resolved ssh binary in --rsh" do
      ssh = Krikri::SynchronizeRsync.resolve_bin_path("ssh")
      skip "no ssh binary on this machine" unless ssh
      argv = Krikri::SynchronizeRsync.build_argv("/local", "root@web:/remote", Hash(String, String).new, dest_port: 22)
      rsh = argv.find! { |arg| arg.starts_with?("--rsh=") }
      rsh.must_equal("--rsh=#{ssh} -S none -o Port=22 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null")
    end

    it "omits the host-key-check pair when verify_host is true" do
      argv = Krikri::SynchronizeRsync.build_argv("/local", "root@web:/remote", {
        "verify_host" => "yes",
      }, dest_port: 22)
      rsh = argv.find! { |arg| arg.starts_with?("--rsh=") }
      rsh.wont_include("StrictHostKeyChecking")
    end

    it "adds no --rsh for two local paths" do
      argv = Krikri::SynchronizeRsync.build_argv("/a", "/b", Hash(String, String).new, dest_port: 22)
      argv.none? { |arg| arg.starts_with?("--rsh=") }.must_equal(true)
    end

    it "respects an rsync_opts-supplied --rsh instead of its own" do
      argv = Krikri::SynchronizeRsync.build_argv("/local", "root@web:/remote", {
        "rsync_opts" => %(["--rsh=/usr/bin/ssh -p 2222"]).to_json,
      }, dest_port: 22)
      argv.any? { |arg| arg.starts_with?("--rsh=ssh -S none") }.must_equal(false)
      argv.must_include("--rsh=/usr/bin/ssh -p 2222")
    end
  end

  describe "format_rsh_target" do
    it "prefixes user@host: for a plain remote path" do
      Krikri::SynchronizeRsync.format_rsh_target("web", "/srv", "deploy")
        .must_equal("deploy@web:/srv")
    end

    it "omits user@ when there is no inventory user" do
      Krikri::SynchronizeRsync.format_rsh_target("web", "/srv", nil)
        .must_equal("web:/srv")
    end

    it "leaves an already-qualified user@host:path untouched" do
      Krikri::SynchronizeRsync.format_rsh_target("web", "other@web:/srv", "deploy")
        .must_equal("other@web:/srv")
    end

    it "leaves an rsync:// URL untouched" do
      Krikri::SynchronizeRsync.format_rsh_target("web", "rsync://web/mod", "deploy")
        .must_equal("rsync://web/mod")
    end

    it "brackets IPv6 hosts" do
      Krikri::SynchronizeRsync.format_rsh_target("::1", "/srv", "deploy")
        .must_equal("[deploy@::1]:/srv")
    end
  end

  describe "changed?" do
    it "is false for an empty (no-op) rsync output" do
      Krikri::SynchronizeRsync.changed?("").must_equal(false)
      Krikri::SynchronizeRsync.changed?("some warning text\n").must_equal(false)
    end

    it "is true when any itemize line is present" do
      Krikri::SynchronizeRsync.changed?("<<CHANGED>>>f.st...... file.txt\n").must_equal(true)
      Krikri::SynchronizeRsync.changed?("<<CHANGED>>cd+++++++++ dir/\n").must_equal(true)
      Krikri::SynchronizeRsync.changed?("<<CHANGED>>*deleting   stale.txt\n").must_equal(true)
    end

    it "treats a leading . itemize char as no-change only under link_dest" do
      out_var = "<<CHANGED>>.f........ hardlinked.txt\n"
      Krikri::SynchronizeRsync.changed?(out_var, link_dest: true).must_equal(false)
      Krikri::SynchronizeRsync.changed?(out_var).must_equal(true)
      Krikri::SynchronizeRsync.changed?("<<CHANGED>>>f.st...... changed.txt\n", link_dest: true).must_equal(true)
    end
  end

  describe "clean_output" do
    it "keeps one line per real change with markers and blanks stripped" do
      Krikri::SynchronizeRsync.clean_output("<<CHANGED>>>f.st...... a\n\n<<CHANGED>>cd+++++++++ b\n")
        .must_equal(">f.st...... a\ncd+++++++++ b\n")
    end

    it "keeps Ansible's trailing newline on the msg but not on an empty capture" do
      # Ansible's msg is out.replace(changed_marker, '') - rsync's raw
      # stdout, trailing newline included (round 995004
      # synchronize_push). An empty stdout stays empty (the idempotent
      # rerun's msg key must keep its "" value).
      Krikri::SynchronizeRsync.clean_output("<<CHANGED>>>f+++++++++ a\n")
        .must_equal(">f+++++++++ a\n")
      Krikri::SynchronizeRsync.clean_output("").must_equal("")
    end
  end

  describe "parse_list" do
    it "parses JSON arrays and comma separation, keeps a repr-looking string raw, and maps nil to empty" do
      # A whole-value `{{ list_var }}` container arg arrives as
      # double-quoted JSON (see substitute_task_params's
      # whole-single-span comment). A value that merely LOOKS like a
      # container (single-quoted repr text - a literal string, or a
      # `{% if %}...{% else %}['a']{% endif %}` block's rendered output)
      # is a plain STRING in ansible-core (live-verified vs
      # ansible-playbook 2.19.11, see apt.cr's parse_package_names) -
      # the old single-quote "repair" turned it into a list
      # Ansible never had.
      Krikri::SynchronizeRsync.parse_list(%(["--a", "--b"])).must_equal(["--a", "--b"])
      Krikri::SynchronizeRsync.parse_list("['--a', '--b']").must_equal(["['--a'", "'--b']"])
      Krikri::SynchronizeRsync.parse_list("--a, --b").must_equal(["--a", "--b"])
      Krikri::SynchronizeRsync.parse_list(nil).must_equal([] of String)
    end
  end

  # Issue #1643: ansible.posix's synchronize resolves rsync with
  # `if '/' not in rsync: rsync = module.get_bin_path(rsync, required=True)`
  # before it spawns anything, and get_bin_path's ValueError becomes the
  # task's fail_json msg - the searched directory list included.
  describe "rsync resolution" do
    it "searches $PATH first and appends only the sbin dirs that exist and are not already there" do
      dirs = Krikri::SynchronizeRsync.bin_path_search_dirs("/a:/sbin:/b")

      dirs.first(3).must_equal(["/a", "/sbin", "/b"])
      dirs.count("/sbin").must_equal(1)
      # /usr/sbin and /usr/local/sbin follow in get_bin_path's own order,
      # each only when this host actually has it.
      expected_tail = ["/usr/sbin", "/usr/local/sbin"].select { |dir| Dir.exists?(dir) }
      dirs.last(expected_tail.size).must_equal(expected_tail) unless expected_tail.empty?
    end

    it "resolves a bare name through the given directories and nil when absent" do
      binary_dir = PluginSpecHelper.tmp_path("sync-spec-bin")
      FileUtils.mkdir_p(binary_dir)
      File.write(File.join(binary_dir, "rsync"), "")
      File.chmod(File.join(binary_dir, "rsync"), 0o755)

      Krikri::SynchronizeRsync.resolve_bin_path("rsync", [binary_dir])
        .must_equal(File.join(binary_dir, "rsync"))
      # A value carrying '/' is used verbatim, never looked up.
      Krikri::SynchronizeRsync.resolve_bin_path("/usr/bin/rsync", [binary_dir])
        .must_equal("/usr/bin/rsync")
      Krikri::SynchronizeRsync.resolve_bin_path("rsync", ["/nonexistent/synchronize-spec-bin"])
        .must_be_nil
    end

    it "reports the searched list in get_bin_path's own wording" do
      Krikri::SynchronizeRsync.missing_executable_error("rsync", ["/a", "/sbin"])
        .must_equal(%(Failed to find required executable "rsync" in paths: /a:/sbin))
    end
  end

  # ansible_rsync_path reaches the module as _local_rsync_path and becomes
  # argv[0]; a value with a slash bypasses get_bin_path.
  describe "_local_rsync_path" do
    it "uses the supplied binary as argv[0]" do
      argv = Krikri::SynchronizeRsync.build_argv("/a", "/b", {
        "_local_rsync_path" => "/opt/rsync/bin/rsync",
      })
      argv.first.must_equal("/opt/rsync/bin/rsync")
    end

    it "defaults to the bare name when absent" do
      Krikri::SynchronizeRsync.build_argv("/a", "/b", Hash(String, String).new)
        .first.must_equal("rsync")
    end
  end

  # ssh_connection_multiplexing: true makes the module leave out its
  # default `-S none` so ssh's own control socket can be reused.
  describe "ssh_connection_multiplexing" do
    it "omits -S none when the option is true" do
      argv = Krikri::SynchronizeRsync.build_argv("/local", "root@web:/remote", {
        "ssh_connection_multiplexing" => "true",
      }, dest_port: 22)
      rsh = argv.find! { |arg| arg.starts_with?("--rsh=") }
      rsh.wont_include("-S none")
      rsh.must_include("-o Port=22")
    end

    it "keeps -S none by default" do
      argv = Krikri::SynchronizeRsync.build_argv("/local", "root@web:/remote", Hash(String, String).new, dest_port: 22)
      argv.find! { |arg| arg.starts_with?("--rsh=") }.must_include("-S none")
    end
  end

  # is_rsh_needed exempts an rsync:// URL on EITHER end - the URL carries
  # its own transport.
  describe "needs_rsh?" do
    it "is false when just one end is an rsync:// URL" do
      Krikri::SynchronizeRsync.needs_rsh?("rsync://web/mod", "/tmp/dest").must_equal(false)
      Krikri::SynchronizeRsync.needs_rsh?("/tmp/src", "rsync://web/mod").must_equal(false)
    end

    it "is true for an ordinary host:path end" do
      Krikri::SynchronizeRsync.needs_rsh?("/tmp/src", "web:/mod").must_equal(true)
    end
  end

  # The module's pre-run guards, word for word.
  describe "module guards" do
    it "detects two rsync:// ends" do
      Krikri::SynchronizeRsync.both_remote?("rsync://a/x", "rsync://b/y").must_equal(true)
      Krikri::SynchronizeRsync.both_remote?("rsync://a/x", "/tmp/y").must_equal(false)
    end

    it "rejects a link_dest that is the dest dirname or its parent" do
      # os.path.dirname("/a/b/") is "/a/b": the trailing slash makes the
      # path its own dirname, which is the recursion the module catches.
      Krikri::SynchronizeRsync.link_dest_recursion_error("/a/b/", ["/a/b/"])
        .must_equal("Hardlinking into a subdirectory of the source would cause recursion. /a/b and /a/b/")
      Krikri::SynchronizeRsync.link_dest_recursion_error("/a/b/", ["/a/"])
        .must_equal("Hardlinking into a subdirectory of the source would cause recursion. /a/b and /a/b/")
      Krikri::SynchronizeRsync.link_dest_recursion_error("/a/b/", ["/c/"]).must_be_nil
      # No trailing slash: dirname is the true parent, so a sibling is safe.
      Krikri::SynchronizeRsync.link_dest_recursion_error("/a/b", ["/a/b"]).must_be_nil
    end

    it "emits --timeout for a negative value too" do
      argv = Krikri::SynchronizeRsync.build_argv("/a", "/b", {"rsync_timeout" => "-5"})
      argv.must_include("--timeout=-5")
    end

    it "keeps an empty rsync_opts element in argv and warns about it" do
      params = {"rsync_opts" => %([""])}
      Krikri::SynchronizeRsync.rsync_opts(params).must_equal([""])
      Krikri::SynchronizeRsync.rsync_opts_warning(params)
        .must_equal(Krikri::SynchronizeRsync::EMPTY_RSYNC_OPT_WARNING)
      Krikri::SynchronizeRsync.rsync_opts_warning({"rsync_opts" => %(["--exclude=x"])}).must_be_nil
    end
  end
end
