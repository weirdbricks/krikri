require "../minitest_helper"
require "file_utils"
require "http/server"

# apt_repository writes to /etc/apt/sources.list.d/, which needs root -
# the earlier specs exercise check_mode only (read-only, safe on a real
# machine); the sources_added/sources_removed ones write for real but
# through the plugin's `_sources_list`/`_sources_list_d` scratch-dir
# seams (same convention as test/integration/apt_repository_param_coverage_test.cr),
# so nothing here touches /etc/apt either.
private def scratch_sources(tag : String) : {String, String}
  dir = File.join(Dir.tempdir, "krikri-aptrepo-fields-#{tag}-#{Random.rand(1_000_000)}")
  list_d = File.join(dir, "sources.list.d")
  Dir.mkdir_p(list_d)
  {File.join(dir, "sources.list"), list_d}
end

# A tiny local stand-in for the Launchpad API (Crystal stdlib HTTP::Server,
# no internet access): answers the metadata shape a live PPA returns
# (200 + signing_key_fingerprint) for one known archive and 404 for
# anything else - a deleted PPA's real answer. The specs point the
# plugin's `_ppa_api_base` seam here so the metadata fetch (and its
# failure shapes) is exercised for real without network access.
private APT_REPO_LP_FINGERPRINT = "0123456789ABCDEF0123456789ABCDEF01234567"

private APT_REPO_LP_TEST_SERVER = HTTP::Server.new do |context|
  case context.request.path
  when "/~nginx/+archive/stable"
    context.response.status_code = 200
    context.response.headers["Content-Type"] = "application/json"
    context.response.print(%({"signing_key_fingerprint": "#{APT_REPO_LP_FINGERPRINT}"}))
  else
    context.response.status_code = 404
  end
end
private APT_REPO_LP_TEST_ADDRESS = APT_REPO_LP_TEST_SERVER.bind_unused_port
spawn { APT_REPO_LP_TEST_SERVER.listen }
Fiber.yield

private APT_REPO_LP_TEST_BASE = "http://#{APT_REPO_LP_TEST_ADDRESS}"

describe "apt_repository plugin" do
  it "reports it would add a repository that isn't present yet (check mode, no real change)" do
    result = PluginSpecHelper.run("apt_repository", {
      "repo"                => "deb https://packages.totally-fake-example.com/repo stable main",
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    result["state"].as_s.must_equal("present")
  end

  it "echoes the repo param verbatim in the result, whitespace included" do
    result = PluginSpecHelper.run("apt_repository", {
      "repo"                => "  deb   https://packages.totally-fake-example.com/repo   stable main  ",
      "_ansible_check_mode" => "true",
    })

    # Real's exit_json(repo=repo) echoes the param as given; only the
    # stored/matched line is normalized (live-verified: the extra
    # spaces and padding are registered back unchanged).
    result["repo"].as_s.must_equal("  deb   https://packages.totally-fake-example.com/repo   stable main  ")
    result["changed"].as_bool.must_equal(true)
  end

  it "reports it would remove a repository when state: absent and it isn't present (no-op either way, safe even without check mode)" do
    result = PluginSpecHelper.run("apt_repository", {
      "repo"  => "deb https://packages.totally-fake-example.com/repo stable main",
      "state" => "absent",
    })

    result["changed"].as_bool.must_equal(false)
    result["state"].as_s.must_equal("absent")
  end

  it "fails with a clear message when repo is missing" do
    result = PluginSpecHelper.run("apt_repository", {} of String => String)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: repo")
  end

  it "fails with a clear message for a line that isn't deb/deb-src or ppa:" do
    result = PluginSpecHelper.run("apt_repository", {"repo" => "not a valid repo line"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Invalid repository string: not a valid repo line")
  end

  # Real rejects a disabled repo line with the InvalidSource text
  # built from the stripped line (leading '#' gone, following space
  # kept - live-verified), and an empty repo with its own message
  # before any sources file is read.
  it "rejects a '#'-prefixed repo line with real's InvalidSource text" do
    result = PluginSpecHelper.run("apt_repository", {"repo" => "# deb https://example.com/repo stable main"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Invalid repository string:  deb https://example.com/repo stable main")
  end

  it "rejects an empty repo with real's non-empty-value message" do
    result = PluginSpecHelper.run("apt_repository", {"repo" => ""})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Please set argument 'repo' to a non-empty value")
  end

  # Real _suggest_filename indexes parts[0] unconditionally, so a
  # bare `deb` crashes the module (live-verified) where a `deb`
  # state: absent never reaches it.
  it "crashes like real on a bare 'deb' repo (suggest-filename index)" do
    sources_list, list_d = scratch_sources("deb-only")
    dir = File.dirname(sources_list)

    result = PluginSpecHelper.run("apt_repository", {
      "repo"            => "deb",
      "update_cache"    => "false",
      "_sources_list"   => sources_list,
      "_sources_list_d" => list_d,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: list index out of range")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "stores a trailing-comment repo line without its comment, like real" do
    sources_list, list_d = scratch_sources("trailing-comment")
    dir = File.dirname(sources_list)

    result = PluginSpecHelper.run("apt_repository", {
      "repo"            => "deb https://example.com/repo stable main # mine",
      "filename"        => "trailing-comment",
      "update_cache"    => "false",
      "_sources_list"   => sources_list,
      "_sources_list_d" => list_d,
    })

    result["changed"].as_bool.must_equal(true)
    result["repo"].as_s.must_equal("deb https://example.com/repo stable main # mine")
    File.read(File.join(list_d, "trailing-comment.list")).must_equal("deb https://example.com/repo stable main\n")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # Real reuses a disabled copy: state: present enables it in place
  # (changed, no new file, no sources_added - live-verified), and a
  # whitespace-variant enabled copy already satisfies the add.
  it "re-enables a disabled copy in place instead of appending a new file" do
    sources_list, list_d = scratch_sources("disabled-add")
    dir = File.dirname(sources_list)
    seed = File.join(list_d, "disabled-seed.list")
    File.write(seed, "#deb https://example.com/repo stable main\n")

    result = PluginSpecHelper.run("apt_repository", {
      "repo"            => "deb https://example.com/repo stable main",
      "update_cache"    => "false",
      "_sources_list"   => sources_list,
      "_sources_list_d" => list_d,
    })

    result["changed"].as_bool.must_equal(true)
    result["sources_added"].as_a.must_be_empty
    File.read(seed).must_equal("deb https://example.com/repo stable main\n")
    Dir.glob(File.join(list_d, "*.list")).must_equal([seed])
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "matches an enabled whitespace-variant copy already in a file" do
    sources_list, list_d = scratch_sources("spacey-seed")
    dir = File.dirname(sources_list)
    seed = File.join(list_d, "spacey-seed.list")
    File.write(seed, "deb   https://example.com/repo   stable main\n")

    result = PluginSpecHelper.run("apt_repository", {
      "repo"            => "deb https://example.com/repo stable main",
      "update_cache"    => "false",
      "_sources_list"   => sources_list,
      "_sources_list_d" => list_d,
    })

    result["changed"].as_bool.must_equal(false)
    File.read(seed).must_equal("deb   https://example.com/repo   stable main\n")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # Real's save rewrites a touched file from its parsed lines: a
  # remove over a trailing-comment seed comes back commented, and
  # duplicate copies all go (live-verified files).
  it "removes every copy and rewrites the file in parsed form" do
    sources_list, list_d = scratch_sources("remove-rewrite")
    dir = File.dirname(sources_list)
    seed = File.join(list_d, "remove-rewrite.list")
    File.write(seed, "deb https://example.com/repo stable main\ndeb https://example.com/repo stable main\ndeb https://example.com/other stable main # keep\n")

    result = PluginSpecHelper.run("apt_repository", {
      "repo"            => "deb https://example.com/repo stable main",
      "state"           => "absent",
      "update_cache"    => "false",
      "_sources_list"   => sources_list,
      "_sources_list_d" => list_d,
    })

    result["changed"].as_bool.must_equal(true)
    File.read(seed).must_equal("deb https://example.com/other stable main # keep\n")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "does not apply mode to a pre-existing target file" do
    sources_list, list_d = scratch_sources("mode-existing")
    dir = File.dirname(sources_list)
    target = File.join(list_d, "mode-existing.list")
    File.write(target, "deb https://already-there.example.com/repo stable main\n")
    File.chmod(target, 0o664)

    result = PluginSpecHelper.run("apt_repository", {
      "repo"            => "deb https://second.example.com/repo stable main",
      "filename"        => "mode-existing",
      "mode"            => "0600",
      "update_cache"    => "false",
      "_sources_list"   => sources_list,
      "_sources_list_d" => list_d,
    })

    result["changed"].as_bool.must_equal(true)
    File.info(target).permissions.to_i.must_equal(0o664)
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # ppa: shorthand (see plugins/apt_repository.cr's own class doc for the
  # full formula breakdown - expands to a real deb line, fetches the PPA
  # metadata from the Launchpad API over HTTP, and exports its signing
  # key via gpg). Real Ansible's add_source calls _get_ppa_info - the
  # metadata fetch - the moment the expanded line is not already one of
  # the enabled sources, check mode included (only the key import is
  # `if not self.module.check_mode`), and returns before it only for a
  # line already present or state: absent. The specs below point the
  # `_ppa_api_base` seam at the local stand-in server above so that fetch
  # is exercised for real without internet access or /etc/apt writes; the
  # actual network+GPG import path was verified by hand in a container
  # instead - see git log.
  it "expands ppa: to the exact real-Ansible deb line shape and reports it would add (check mode)" do
    sources_list, list_d = scratch_sources("ppa-check")

    result = PluginSpecHelper.run("apt_repository", {
      "repo" => "ppa:nginx/stable", "codename" => "jammy", "_ansible_check_mode" => "true",
      "_ppa_api_base" => APT_REPO_LP_TEST_BASE,
      "_sources_list" => sources_list, "_sources_list_d" => list_d,
    })

    result["changed"].as_bool.must_equal(true)
    # The result echoes the ppa: param verbatim, not the expanded line.
    result["repo"].as_s.must_equal("ppa:nginx/stable")
  end

  # Issue #1428 (dmitrybelyakov.localcloud-nginx): Ansible's add_source
  # calls _key_already_exists - `apt-key export <fingerprint>` under
  # check_rc=True - BEFORE its check_mode gate, so a host whose apt-key
  # cannot run at all (the binary is there, gnupg is not: apt-key's own
  # first check exits 255 with "E: gnupg, gnupg2 and gnupg1 do not seem
  # to be installed") fails the ppa task in check mode too, with
  # run_command's cmd/rc/stderr result. Skipping the probe reported
  # changed and ran the rest of the play, where real stopped here.
  it "fails a check-mode ppa: add when apt-key cannot run, like real's pre-check_mode key probe (issue #1428)" do
    sources_list, list_d = scratch_sources("ppa-apt-key-fails")
    bin_dir = PluginSpecHelper.tmp_path("apt-key-fails-bin")
    Dir.mkdir_p(bin_dir)
    fake_apt_key = File.join(bin_dir, "apt-key")
    File.write(fake_apt_key, <<-SH)
#!/bin/sh
echo >&2 "E: gnupg, gnupg2 and gnupg1 do not seem to be installed, but one of them is required for this operation"
exit 255
SH
    File.chmod(fake_apt_key, 0o755)

    result = PluginSpecHelper.run("apt_repository", {
      "repo" => "ppa:nginx/stable", "codename" => "jammy", "_ansible_check_mode" => "true",
      "_ppa_api_base" => APT_REPO_LP_TEST_BASE,
      "_sources_list" => sources_list, "_sources_list_d" => list_d,
    }, env: {"PATH" => "#{bin_dir}:#{ENV["PATH"]?}"})

    result["changed"].as_bool.must_equal(false)
    result["failed"].as_bool.must_equal(true)
    result["rc"].as_i.must_equal(255)
    result["msg"].as_s.must_equal("E: gnupg, gnupg2 and gnupg1 do not seem to be installed, but one of them is required for this operation")
    result["cmd"].as_s.must_equal("#{fake_apt_key} export #{APT_REPO_LP_FINGERPRINT}")
    result["stderr_lines"].as_a.map(&.as_s).must_equal([result["msg"].as_s])
  end

  # Issue #1051 (marauderxtreme.local_system's "Activate all neat PPAs"):
  # ppa:dawidd0811/neofetch was deleted upstream, and a check-mode run
  # must fail on it exactly like a real one - Ansible fails the task with
  # "failed to fetch PPA information, error was: HTTP Error 404: Not
  # Found" even under --check (its metadata fetch is not check_mode-gated)
  # and the failed task stops the play, where this engine reported
  # changed and ran the whole tail of the play on its own.
  it "fails a check-mode ppa: add when the Launchpad API answers 404 (issue #1051)" do
    sources_list, list_d = scratch_sources("ppa-404-check")

    result = PluginSpecHelper.run("apt_repository", {
      "repo" => "ppa:dawidd0811/neofetch", "codename" => "jammy", "_ansible_check_mode" => "true",
      "_ppa_api_base" => APT_REPO_LP_TEST_BASE,
      "_sources_list" => sources_list, "_sources_list_d" => list_d,
    })

    result["changed"].as_bool.must_equal(false)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("failed to fetch PPA information, error was: HTTP Error 404: Not Found")
  end

  it "fails a real ppa: add when the Launchpad API answers 404 before writing anything" do
    sources_list, list_d = scratch_sources("ppa-404-real")

    result = PluginSpecHelper.run("apt_repository", {
      "repo" => "ppa:dawidd0811/neofetch", "codename" => "jammy",
      "_ppa_api_base" => APT_REPO_LP_TEST_BASE,
      "_sources_list" => sources_list, "_sources_list_d" => list_d,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("failed to fetch PPA information, error was: HTTP Error 404: Not Found")
    File.exists?(sources_list).must_equal(false)
    Dir.glob(File.join(list_d, "*")).must_be_empty
  end

  it "answers ok for a check-mode ppa: whose line is already present without touching the API" do
    sources_list, list_d = scratch_sources("ppa-present")
    File.write(sources_list, "deb https://ppa.launchpadcontent.net/nginx/stable/ubuntu jammy main\n")

    result = PluginSpecHelper.run("apt_repository", {
      "repo" => "ppa:nginx/stable", "codename" => "jammy", "_ansible_check_mode" => "true",
      "_ppa_api_base" => "http://127.0.0.1:1",
      "_sources_list" => sources_list, "_sources_list_d" => list_d,
    })

    result["changed"].as_bool.must_equal(false)
    result["state"].as_s.must_equal("present")
    result["repo"].as_s.must_equal("ppa:nginx/stable")
  end

  it "reports a ppa: repository already absent as a no-op (state: absent, no network)" do
    result = PluginSpecHelper.run("apt_repository", {
      "repo" => "ppa:nginx/stable", "codename" => "jammy", "state" => "absent",
    })

    result["changed"].as_bool.must_equal(false)
    result["repo"].as_s.must_equal("ppa:nginx/stable")
  end

  # Real Ansible's UbuntuSourcesList does `codename or distro.codename`, so
  # an empty-string codename falls back to the host codename (the
  # redis_cluster role ships the default `apt_repository_codename: ''` and
  # still ends up with a valid deb line). The plugin detects the fallback
  # from the spec host's own /etc/os-release, so pin the expected codename
  # to that file and skip where a host has none.
  it "falls back to the host codename when codename is an empty string (check mode)" do
    host_codename = File.read("/etc/os-release").each_line
      .find(&.starts_with?("VERSION_CODENAME="))
      .try(&.split('=', 2)[1].strip.strip('"').presence)
    skip("test host /etc/os-release has no VERSION_CODENAME") unless host_codename

    sources_list = PluginSpecHelper.tmp_path("codename-empty", "sources.list")
    list_d = PluginSpecHelper.tmp_path("codename-empty", "sources.list.d")
    FileUtils.mkdir_p(list_d)

    result = PluginSpecHelper.run("apt_repository", {
      "repo"                => "ppa:nginx/stable",
      "codename"            => "",
      "_ansible_check_mode" => "true",
      "_ppa_api_base"       => APT_REPO_LP_TEST_BASE,
      "_sources_list"       => sources_list,
      "_sources_list_d"     => list_d,
    })

    result["changed"].as_bool.must_equal(true)
    result["repo"].as_s.must_equal("ppa:nginx/stable")
  end

  # Real apt_repository's sources_added/sources_removed: the full paths
  # of the sources files whose valid-line set appeared/disappeared with
  # the operation (its SourcesList dump keys, live-verified against
  # ansible-core 2.19.11). Adding a line to an EXISTING non-empty file
  # reports neither; a file created by the add lands in sources_added,
  # one emptied/deleted by the remove in sources_removed.
  describe "sources_added/sources_removed result fields" do
    it "lists the created file in sources_added when the add creates it" do
      sources_list, list_d = scratch_sources("added")
      dir = File.dirname(sources_list)

      result = PluginSpecHelper.run("apt_repository", {
        "repo"            => "deb https://packages.totally-fake-example.com/repo stable main",
        "filename"        => "fields-created",
        "update_cache"    => "false",
        "_sources_list"   => sources_list,
        "_sources_list_d" => list_d,
      })

      result["changed"].as_bool.must_equal(true)
      result["sources_added"].as_a.map(&.as_s).must_equal([File.join(list_d, "fields-created.list")])
      result["sources_removed"].as_a.must_be_empty
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    it "reports neither field when the add appends to an existing non-empty file" do
      sources_list, list_d = scratch_sources("append")
      dir = File.dirname(sources_list)
      target = File.join(list_d, "fields-append.list")
      File.write(target, "deb https://already-there.example.com/repo stable main\n")

      result = PluginSpecHelper.run("apt_repository", {
        "repo"            => "deb https://second.example.com/repo stable main",
        "filename"        => "fields-append",
        "update_cache"    => "false",
        "_sources_list"   => sources_list,
        "_sources_list_d" => list_d,
      })

      result["changed"].as_bool.must_equal(true)
      result["sources_added"].as_a.must_be_empty
      result["sources_removed"].as_a.must_be_empty
      File.read_lines(target).size.must_equal(2)
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    it "lists the file in sources_removed when the remove empties it" do
      sources_list, list_d = scratch_sources("removed")
      dir = File.dirname(sources_list)
      target = File.join(list_d, "fields-removed.list")
      File.write(target, "deb https://packages.totally-fake-example.com/repo stable main\n")

      result = PluginSpecHelper.run("apt_repository", {
        "repo"            => "deb https://packages.totally-fake-example.com/repo stable main",
        "state"           => "absent",
        "update_cache"    => "false",
        "_sources_list"   => sources_list,
        "_sources_list_d" => list_d,
      })

      result["changed"].as_bool.must_equal(true)
      result["sources_added"].as_a.must_be_empty
      result["sources_removed"].as_a.map(&.as_s).must_equal([target])
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    it "reports neither field when the remove leaves other lines behind" do
      sources_list, list_d = scratch_sources("kept")
      dir = File.dirname(sources_list)
      target = File.join(list_d, "fields-kept.list")
      File.write(target, "deb https://packages.totally-fake-example.com/repo stable main\ndeb https://other.example.com/repo stable main\n")

      result = PluginSpecHelper.run("apt_repository", {
        "repo"            => "deb https://packages.totally-fake-example.com/repo stable main",
        "state"           => "absent",
        "update_cache"    => "false",
        "_sources_list"   => sources_list,
        "_sources_list_d" => list_d,
      })

      result["changed"].as_bool.must_equal(true)
      result["sources_added"].as_a.must_be_empty
      result["sources_removed"].as_a.must_be_empty
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    it "reports both empty on an already-satisfied no-op" do
      sources_list, list_d = scratch_sources("noop")
      dir = File.dirname(sources_list)
      File.write(File.join(list_d, "fields-noop.list"), "deb https://packages.totally-fake-example.com/repo stable main\n")

      result = PluginSpecHelper.run("apt_repository", {
        "repo"            => "deb https://packages.totally-fake-example.com/repo stable main",
        "update_cache"    => "false",
        "_sources_list"   => sources_list,
        "_sources_list_d" => list_d,
      })

      result["changed"].as_bool.must_equal(false)
      result["sources_added"].as_a.must_be_empty
      result["sources_removed"].as_a.must_be_empty
    ensure
      FileUtils.rm_rf(dir) if dir
    end
  end

  # Issue #1445: real apt_repository's `diff` is built from the
  # SourcesList dump map and only covers files whose key appears or
  # disappears, so a created (or emptied) sources file gets a
  # "/dev/null" sided entry, while appending to a file that already has
  # lines gets NONE (live-verified against ansible-core 2.21.6, check
  # mode included - the diff is built before real's save gate).
  describe "diff result field" do
    it "reports the created file as a /dev/null -> after diff entry" do
      sources_list, list_d = scratch_sources("diff-created")
      dir = File.dirname(sources_list)
      target = File.join(list_d, "diff-created.list")

      result = PluginSpecHelper.run("apt_repository", {
        "repo"            => "deb https://packages.totally-fake-example.com/repo stable main",
        "filename"        => "diff-created",
        "update_cache"    => "false",
        "_ansible_diff"   => "true",
        "_sources_list"   => sources_list,
        "_sources_list_d" => list_d,
      })

      entries = result["diff"].as_a
      entries.size.must_equal(1)
      entries[0]["before"].as_s.must_equal("")
      entries[0]["after"].as_s.must_equal("deb https://packages.totally-fake-example.com/repo stable main\n")
      entries[0]["before_header"].as_s.must_equal("/dev/null")
      entries[0]["after_header"].as_s.must_equal(target)
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    it "reports no diff entry when the add appends to a file that already has lines" do
      sources_list, list_d = scratch_sources("diff-append")
      dir = File.dirname(sources_list)
      File.write(File.join(list_d, "diff-append.list"), "deb https://already-there.example.com/repo stable main\n")

      result = PluginSpecHelper.run("apt_repository", {
        "repo"            => "deb https://second.example.com/repo stable main",
        "filename"        => "diff-append",
        "update_cache"    => "false",
        "_ansible_diff"   => "true",
        "_sources_list"   => sources_list,
        "_sources_list_d" => list_d,
      })

      result["changed"].as_bool.must_equal(true)
      result["diff"].as_a.must_be_empty
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    it "reports the emptied file as a before -> /dev/null diff entry on remove" do
      sources_list, list_d = scratch_sources("diff-removed")
      dir = File.dirname(sources_list)
      target = File.join(list_d, "diff-removed.list")
      File.write(target, "deb https://packages.totally-fake-example.com/repo stable main\n")

      result = PluginSpecHelper.run("apt_repository", {
        "repo"            => "deb https://packages.totally-fake-example.com/repo stable main",
        "state"           => "absent",
        "update_cache"    => "false",
        "_ansible_diff"   => "true",
        "_sources_list"   => sources_list,
        "_sources_list_d" => list_d,
      })

      entries = result["diff"].as_a
      entries.size.must_equal(1)
      entries[0]["before"].as_s.must_equal("deb https://packages.totally-fake-example.com/repo stable main\n")
      entries[0]["after"].as_s.must_equal("")
      entries[0]["before_header"].as_s.must_equal(target)
      entries[0]["after_header"].as_s.must_equal("/dev/null")
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    it "reports no diff entry when the remove leaves other lines behind" do
      sources_list, list_d = scratch_sources("diff-kept")
      dir = File.dirname(sources_list)
      target = File.join(list_d, "diff-kept.list")
      File.write(target, "deb https://keep.example.com/repo stable main\ndeb https://packages.totally-fake-example.com/repo stable main\n")

      result = PluginSpecHelper.run("apt_repository", {
        "repo"            => "deb https://packages.totally-fake-example.com/repo stable main",
        "state"           => "absent",
        "update_cache"    => "false",
        "_ansible_diff"   => "true",
        "_sources_list"   => sources_list,
        "_sources_list_d" => list_d,
      })

      result["changed"].as_bool.must_equal(true)
      result["diff"].as_a.must_be_empty
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    it "reports the diff entry in check mode too, where nothing is written" do
      sources_list, list_d = scratch_sources("diff-check")
      dir = File.dirname(sources_list)
      target = File.join(list_d, "diff-check.list")

      result = PluginSpecHelper.run("apt_repository", {
        "repo"                => "deb https://packages.totally-fake-example.com/repo stable main",
        "filename"            => "diff-check",
        "update_cache"        => "false",
        "_ansible_diff"       => "true",
        "_ansible_check_mode" => "true",
        "_sources_list"       => sources_list,
        "_sources_list_d"     => list_d,
      })

      result["changed"].as_bool.must_equal(true)
      entries = result["diff"].as_a
      entries.size.must_equal(1)
      entries[0]["after"].as_s.must_equal("deb https://packages.totally-fake-example.com/repo stable main\n")
      entries[0]["after_header"].as_s.must_equal(target)
      File.exists?(target).must_equal(false)
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    it "keeps diff an empty list when diff mode wasn't asked for" do
      sources_list, list_d = scratch_sources("diff-off")
      dir = File.dirname(sources_list)

      result = PluginSpecHelper.run("apt_repository", {
        "repo"            => "deb https://packages.totally-fake-example.com/repo stable main",
        "filename"        => "diff-off",
        "update_cache"    => "false",
        "_sources_list"   => sources_list,
        "_sources_list_d" => list_d,
      })

      result["changed"].as_bool.must_equal(true)
      result["diff"].as_a.must_be_empty
    ensure
      FileUtils.rm_rf(dir) if dir
    end
  end
end
