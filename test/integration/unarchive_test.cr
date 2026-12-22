require "../minitest_helper"
require "file_utils"
require "http/server"

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

# crystal spec created the fixture tree once in Spec.before_suite
# (rm_rf + mkdir fresh); the minitest entrypoint runs file-level setup
# at require time instead, unique per process.
private TMP_DIR = begin
  dir = File.join(Dir.tempdir, "unarchive-#{Random::Secure.hex(4)}")
  FileUtils.rm_rf(dir) if Dir.exists?(dir)
  Dir.mkdir_p(File.join(dir, "src", "sub"))
  File.write(File.join(dir, "src", "a.txt"), "hello")
  File.write(File.join(dir, "src", "sub", "b.txt"), "nested")
  `tar czf #{File.join(dir, "archive.tar.gz")} -C #{File.join(dir, "src")} .`
  `cd #{dir} && zip -qr archive.zip src`

  # A zip containing a symlink member (`zip -y` stores it as an actual
  # symlink, matching how e.g. square/sudo_pair's own GitHub release
  # archive links a shared LICENSE/README into several sub-crate dirs) -
  # regression fixture for zip_changed?'s own symlink handling.
  Dir.mkdir_p(File.join(dir, "symlink_src"))
  File.write(File.join(dir, "symlink_src", "real.txt"), "real content")
  File.symlink("real.txt", File.join(dir, "symlink_src", "link.txt"))
  `cd #{File.join(dir, "symlink_src")} && zip -qy #{File.join(dir, "symlink.zip")} real.txt link.txt`

  # A zip whose members sit under a directory - mullholland.rclone's own
  # rclone-<version>-linux-amd64/rclone shape (issue #1200), the fixture
  # extra_opts: ['-j', '-o'] exists to junk down to basenames.
  Dir.mkdir_p(File.join(dir, "nested_zip_src", "rclone-v1.76.0-linux-amd64"))
  File.write(File.join(dir, "nested_zip_src", "rclone-v1.76.0-linux-amd64", "rclone"), "binary")
  `cd #{File.join(dir, "nested_zip_src")} && zip -qr #{File.join(dir, "nested.zip")} rclone-v1.76.0-linux-amd64`

  # A release zip whose member timestamps were recorded while the
  # recording zone was on DST (2025-08-21 03:17:31 EDT) - the shape
  # hashicorp's own vagrant release zip has, and what the #2367 spec
  # needs to tell a standard-time conversion apart from real ansible's.
  # Built under the TZ that spec pins both of its runs to, so the DOS
  # wall clock and the UT extra field's epoch agree on any host.
  Dir.mkdir_p(File.join(dir, "dst_zip_src"))
  File.write(File.join(dir, "dst_zip_src", "vagrant"), "binary")
  `TZ=America/New_York touch -d '2025-08-21 03:17:31' #{File.join(dir, "dst_zip_src", "vagrant")}`
  `cd #{File.join(dir, "dst_zip_src")} && TZ=America/New_York zip -q #{File.join(dir, "dst.zip")} vagrant`

  # A zip whose listing starts with the top directory and then its nested
  # directories - bbaassssiiee.wso2db's wso2am pack shape (issue #1818).
  # With a directory member listed before its children, real's per-member
  # attribute pass removes that directory's search bit before reaching the
  # child, and its lstat on the child is what fails.
  Dir.mkdir_p(File.join(dir, "searchless_zip_src", "pack-1.0", "repository", "conf"))
  File.write(File.join(dir, "searchless_zip_src", "pack-1.0", "LICENSE.txt"), "license")
  File.write(File.join(dir, "searchless_zip_src", "pack-1.0", "repository", "conf", "carbon.xml"), "conf")
  `cd #{File.join(dir, "searchless_zip_src")} && zip -qr #{File.join(dir, "searchless.zip")} pack-1.0`

  # A GitHub-release-shaped archive: everything nested one level down
  # inside a single top-level directory (`myproject-1.0/...`), the shape
  # extra_opts: ['--strip-components=1'] exists to flatten.
  Dir.mkdir_p(File.join(dir, "wrapped", "myproject-1.0"))
  File.write(File.join(dir, "wrapped", "myproject-1.0", "index.php"), "<?php")
  `tar czf #{File.join(dir, "wrapped.tar.gz")} -C #{File.join(dir, "wrapped")} myproject-1.0`

  # An archive whose embedded owner (99999:99999, `tar --owner=`/`--group=`
  # fake the recorded metadata without needing real root) never matches
  # the extracting (non-root) user - exactly what a real release tarball
  # built on someone else's machine looks like. Doesn't need real root to
  # build.
  Dir.mkdir_p(File.join(dir, "foreign_owner_src"))
  File.write(File.join(dir, "foreign_owner_src", "bin.txt"), "payload")
  `tar --owner=99999 --group=99999 -czf #{File.join(dir, "foreign_owner.tar.gz")} -C #{File.join(dir, "foreign_owner_src")} bin.txt`

  # An archive whose listing carries NO explicit directory entries at
  # all (built by naming an individual FILE on the tar command line -
  # the shape apache-zookeeper-*.tar.gz has: every member a file, no
  # dir members, yet real's unarchive still owner-adjusts the
  # directories it synthesizes). Regression fixture for round 5420000
  # (bilalcaliskan.zookeeper): the extracted TOP dir kept its
  # archive-embedded ownership here, so the role's later
  # `file: state=directory owner:` over it reported changed where real
  # reported ok.
  Dir.mkdir_p(File.join(dir, "no_dir_entries_src", "top"))
  File.write(File.join(dir, "no_dir_entries_src", "top", "inner.txt"), "inner")
  `tar --owner=12345 --group=12345 -czf #{File.join(dir, "no_dir_entries.tar.gz")} -C #{File.join(dir, "no_dir_entries_src")} top/inner.txt`

  # A GitHub-release-shaped archive with SEVERAL top-level members
  # (darkwizard242.hugo/awsnuke's own real shape: a release tarball
  # bundling the binary alongside README.md/LICENSE) - the fixture
  # extra_opts: [hugo] (a plain member NAME, not a tar flag) exists to
  # extract just one member out of.
  Dir.mkdir_p(File.join(dir, "multi_member_src"))
  File.write(File.join(dir, "multi_member_src", "hugo"), "binary")
  File.write(File.join(dir, "multi_member_src", "README.md"), "readme")
  File.write(File.join(dir, "multi_member_src", "LICENSE"), "license")
  `tar czf #{File.join(dir, "multi_member.tar.gz")} -C #{File.join(dir, "multi_member_src")} hugo README.md LICENSE`

  # The same three members as an UNCOMPRESSED tar - the shape kpg's
  # 000003-multi-unarchive-chaos row unpacks (issue #2650), where real's
  # pick_handler lands on TarArchive rather than TgzArchive.
  `tar cf #{File.join(dir, "multi_member.tar")} -C #{File.join(dir, "multi_member_src")} hugo README.md LICENSE`

  # An archive whose member name escapes dest (`../evil.txt`, built with
  # --transform because GNU tar itself strips a ../ prefix it is handed
  # on the command line). tar refuses to EXTRACT such a member ("Member
  # name contains '..'", exit 2) while the preceding `tar --compare`
  # idempotency probe still reports a change (its own leading-../
  # stripping makes the probe warn "Cannot stat: No such file or
  # directory", which the plugin reads as changed) - so this fixture is
  # the deterministic way to reach the extraction-failure branch without
  # mocking the tar binary.
  Dir.mkdir_p(File.join(dir, "traversal_src"))
  File.write(File.join(dir, "traversal_src", "payload.txt"), "payload")
  `tar czf #{File.join(dir, "traversal.tar.gz")} --transform 's|.*|../evil.txt|' -C #{File.join(dir, "traversal_src")} payload.txt`

  # A GitHub-release-shaped tarball whose wrapper dir carries a LICENSE
  # member beside the binary (foi.sing_box's own real shape:
  # sing-box-1.14.3-linux-amd64-musl/{LICENSE,sing-box}) - the fixture
  # for the exclude: + --strip-components=1 interaction, where the
  # excluded member matches only under tar's UNANCHORED
  # component-boundary exclude matching and, once stripped, would
  # otherwise name a path under dest that was never extracted.
  Dir.mkdir_p(File.join(dir, "wrapped_license_src", "sing-box-1.14.3-linux-amd64-musl"))
  File.write(File.join(dir, "wrapped_license_src", "sing-box-1.14.3-linux-amd64-musl", "sing-box"), "binary")
  File.write(File.join(dir, "wrapped_license_src", "sing-box-1.14.3-linux-amd64-musl", "LICENSE"), "license")
  `tar czf #{File.join(dir, "wrapped_with_license.tar.gz")} -C #{File.join(dir, "wrapped_license_src")} sing-box-1.14.3-linux-amd64-musl`
  dir
end

# A tiny local HTTP server serving the tar.gz built above, plus a
# redirect - Ansible's own unarchive module fetches src: first
# when remote_src: true and src: contains "://" (GitHub's own release-
# asset URLs are themselves a redirect to a signed storage URL, so
# redirect-following isn't optional here).
UNARCHIVE_TEST_SERVER = HTTP::Server.new do |context|
  case context.request.path
  when "/archive.tar.gz"
    context.response.status_code = 200
    context.response.headers["Content-Type"] = "application/gzip"
    IO.copy(File.open(File.join(TMP_DIR, "archive.tar.gz")), context.response)
  when "/redirect.tar.gz"
    context.response.status_code = 302
    context.response.headers["Location"] = "/archive.tar.gz"
  else
    context.response.status_code = 404
  end
end
UNARCHIVE_TEST_ADDRESS = UNARCHIVE_TEST_SERVER.bind_unused_port
spawn { UNARCHIVE_TEST_SERVER.listen }
Fiber.yield
UNARCHIVE_BASE = "http://#{UNARCHIVE_TEST_ADDRESS}"

private def fresh_dest(name : String) : String
  path = File.join(TMP_DIR, name)
  FileUtils.rm_rf(path) if Dir.exists?(path)
  Dir.mkdir_p(path)
  path
end

describe "unarchive plugin" do
  it "extracts a tar.gz, preserving directory structure" do
    dest = fresh_dest("tar-extract")
    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.tar.gz"), "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    result["handler"].as_s.must_equal("TgzArchive")
    File.read(File.join(dest, "a.txt")).must_equal("hello")
    File.read(File.join(dest, "sub", "b.txt")).must_equal("nested")
  end

  it "applies mode: recursively to every extracted file, including dest itself when the archive has its own './' entry" do
    # Real bug found benchmarking robertdebock.nextcloud: `owner:`/
    # `group:` used to only ever be applied to the DESTINATION
    # DIRECTORY itself (a `chown #{owner} #{dest}`, no `-R`), while
    # ansible-playbook's own unarchive module does a final pass
    # applying owner:/group:/mode: to every extracted path. Left
    # everything but dest itself at its archive-native ownership -
    # broke a role's downstream `occ` commands relying on the extracted
    # tree being fully owned by the web server user ("Cannot write
    # into 'apps' directory"). Using mode: here (not owner:/group:)
    # since the spec runs as a normal user and can't chown to an
    # arbitrary user/group without root.
    #
    # This fixture's own archive.tar.gz was built via `tar czf ... .`
    # (archiving the CURRENT directory), so it carries a self-
    # referential "./" member for its own top-level directory - live-
    # verified against ansible-core 2.19.11: Ansible applies a
    # requested mode:/owner: to dest ITSELF in exactly this shape (dest
    # preset to one mode, the archive's own embedded "./" entry
    # recording a different one, and the task's own explicit mode:
    # requested - all three distinct - converges to the TASK's
    # requested mode winning, not the pre-existing one and not the
    # archive-embedded one). See the sibling "never touches an
    # unrelated sibling file" spec below for the different, ALSO real,
    # mongodb_exporter shape (an archive with no "./" entry at all,
    # where dest is never one of the archive's own members and stays
    # untouched).
    dest = fresh_dest("tar-recursive-mode")
    result = PluginSpecHelper.run("unarchive", {
      "src"  => File.join(TMP_DIR, "archive.tar.gz"),
      "dest" => dest,
      "mode" => "0700",
    })

    result["changed"].as_bool.must_equal(true)
    (File.info(dest).permissions.value & 0o777).must_equal(0o700)
    (File.info(File.join(dest, "a.txt")).permissions.value & 0o777).must_equal(0o700)
    (File.info(File.join(dest, "sub", "b.txt")).permissions.value & 0o777).must_equal(0o700)

    # A warm rerun (nothing left to extract) must reapply the same
    # attributes to dest and every member again, matching
    # Ansible's own "every run, not just an initial extraction" pass.
    result = PluginSpecHelper.run("unarchive", {
      "src"  => File.join(TMP_DIR, "archive.tar.gz"),
      "dest" => dest,
      "mode" => "0700",
    })
    result["changed"].as_bool.must_equal(false)
    (File.info(dest).permissions.value & 0o777).must_equal(0o700)
    (File.info(File.join(dest, "a.txt")).permissions.value & 0o777).must_equal(0o700)
    (File.info(File.join(dest, "sub", "b.txt")).permissions.value & 0o777).must_equal(0o700)
  end

  it "never touches an unrelated sibling file, or dest itself, when the archive names its members explicitly (no './' entry)" do
    # The mongodb_exporter fix above (dest itself untouched) still left
    # a blanket `find dest -mindepth 1 -exec ... +` reaching every OTHER
    # pre-existing file under dest too - Ansible's own unarchive
    # module only ever applies owner:/group:/mode: to the archive's own
    # extracted members (dest/<member>, ansible#35426), never to
    # anything else that happens to already live there. Found live via
    # buluma.daemonize (a 400-role regression sweep): its own get_url:
    # downloads a tarball into the SAME dir (dest: /root) its own
    # unarchive: task later extracts into with mode: "0755" - the old
    # blanket find chmod'd the just-downloaded tarball from 0644 to
    # 0755 too, so get_url's own idempotency check saw a "corrupted"
    # mode on the next run and reported changed: true where
    # Ansible (which never touches anything outside the archive's own
    # member list) stayed unchanged.
    #
    # Uses wrapped.tar.gz (built via `tar czf ... -C wrapped
    # myproject-1.0`, naming the directory explicitly rather than
    # archiving "."), so dest itself is genuinely never one of the
    # archive's own members here - unlike the "./"-entry fixture above,
    # where live verification against Ansible showed dest DOES
    # get the requested mode (a different, equally real shape).
    dest = fresh_dest("tar-unrelated-sibling")
    dest_mode_before = File.info(dest).permissions.value & 0o777
    sibling = File.join(dest, "unrelated-sibling.txt")
    File.write(sibling, "not part of the archive\n")
    File.chmod(sibling, 0o644)

    result = PluginSpecHelper.run("unarchive", {
      "src"  => File.join(TMP_DIR, "wrapped.tar.gz"),
      "dest" => dest,
      "mode" => "0700",
    })

    result["changed"].as_bool.must_equal(true)
    (File.info(dest).permissions.value & 0o777).must_equal(dest_mode_before)
    (File.info(File.join(dest, "myproject-1.0", "index.php")).permissions.value & 0o777).must_equal(0o700)
    (File.info(sibling).permissions.value & 0o777).must_equal(0o644)
  end

  it "fails an unresolvable owner: with basic.py's own wording and the first member's path info" do
    # Proactive audit fix (same "real command failure silently
    # discarded" shape as apt_repository.cr's own update_cache bug and
    # sysctl.cr's own apply_kernel_value bug found this round):
    # apply_dest_attributes used to discard chown/chgrp/chmod's exit
    # code entirely - a bogus owner: name (a real, common typo/stale-
    # variable mistake) silently "succeeded" instead of failing the
    # task, matching Ansible's own AnsibleModule.set_owner_if_
    # different behavior of failing on a real chown error.
    #
    # set_owner_if_different resolves the NAME before it compares the
    # path's current uid, and its fail_json(path=..., msg='chown
    # failed: failed to look up user <name>') never receives res_args
    # (issue #2061): the failure carries the FIRST member's stat block,
    # no dest/src/handler/extract_results keys, and the executor's
    # default changed: false - even when the extraction before it did
    # change the tree.
    dest = fresh_dest("tar-bad-owner")
    result = PluginSpecHelper.run("unarchive", {
      "src"   => File.join(TMP_DIR, "no_dir_entries.tar.gz"),
      "dest"  => dest,
      "owner" => "crystal_ansible_spec_nonexistent_user",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("chown failed: failed to look up user crystal_ansible_spec_nonexistent_user")
    result["path"].as_s.must_equal(File.join(dest, "top", "inner.txt"))
    result["state"].as_s.must_equal("file")
    result["size"].as_i.must_equal(5)
    result.as_h.has_key?("dest").must_equal(false)
    result.as_h.has_key?("extract_results").must_equal(false)
    # The registered result's key order real emits, live-verified vs
    # 2.21.6: the controller's changed/exception around fail_json's
    # failed/msg/path, then add_path_info's stat block.
    result.as_h.keys.must_equal(%w[changed failed exception msg path uid gid owner group mode state size])
  end

  it "fails an unresolvable group: with basic.py's own wording, before any chgrp runs" do
    # The chaos shape issue #2061 pinned: `group: '{{ ''{{ kpg_group
    # }}'' }}'` renders once to the literal `{{ kpg_group }}`, which is
    # no group name on any host. Real's set_group_if_different hits
    # KeyError in grp.getgrnam and fail_json's on the first member's
    # path; krikri used to hand the literal to chgrp and report its own
    # "Failed to set group under <dest>: chgrp: invalid group: ..."
    # with changed: true.
    dest = fresh_dest("tar-bad-group")
    result = PluginSpecHelper.run("unarchive", {
      "src"   => File.join(TMP_DIR, "no_dir_entries.tar.gz"),
      "dest"  => dest,
      "group" => "{{ kpg_group }}",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("chgrp failed: failed to look up group {{ kpg_group }}")
    result["path"].as_s.must_equal(File.join(dest, "top", "inner.txt"))
    result["state"].as_s.must_equal("file")
    result["size"].as_i.must_equal(5)
    result.as_h.has_key?("dest").must_equal(false)
  end

  it "fails with the real fail_json shape (msg plus handler/dest/src/extract_results plus dest path info) when extraction itself fails" do
    # Real unarchive.py reports an extraction failure as
    # fail_json(msg="failed to unpack <src> to <dest>", **res_args) with
    # res_args = {handler, dest, src, extract_results}, and its
    # fail_json runs add_path_info over the result, so the dest's stat
    # fields ride along too - the real captured output for
    # igor_nikiforov.etcd's failed extraction (issue #528) sorts out as
    # changed, dest, extract_results, gid, group, handler, mode, msg,
    # owner, size, src, state, uid. Previously this engine returned only
    # a bare "failed to extract <src>" msg, losing the command/rc/output
    # a role's changed_when: may read.
    #
    # extract_results.cmd is the tar command as a JSON ARRAY (argv),
    # with the tar binary resolved to its absolute path - real builds
    # every tar command through get_bin_path('gtar')/('tar') and reports
    # the list itself (issue #528's real failure carries
    # "/usr/bin/tar", "--extract", ... as an array).
    dest = fresh_dest("tar-extract-failure")
    src = File.join(TMP_DIR, "traversal.tar.gz")
    result = PluginSpecHelper.run("unarchive", {"src" => src, "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("failed to unpack #{src} to #{dest}")
    result["handler"].as_s.must_equal("TgzArchive")
    result["dest"].as_s.must_equal(dest)
    result["src"].as_s.must_equal(src)
    extract_results = result["extract_results"]
    extract_results["rc"].as_i.must_equal(2)
    extract_results["err"].as_s.must_include("Member name contains '..'")
    cmd = extract_results["cmd"].as_a.map(&.as_s)
    cmd.first.must_match(/\/g?tar$/)
    cmd[1].must_equal("--extract")
    cmd.must_include(dest)
    cmd.must_include(src)
    # dest is an existing directory by the time extraction runs, so the
    # add_path_info block reports it as one.
    result["state"].as_s.must_equal("directory")
    assert result["size"].as_i > 0
    result["owner"].as_s.wont_be_empty
    result["group"].as_s.wont_be_empty
    result["mode"].as_s.must_match(/\A0?[0-7]{3,4}\z/)
    result["uid"].as_i.wont_be_nil
    result["gid"].as_i.wont_be_nil
    # Wire key order matches the real fail_json shape: the module's own
    # dict (sorted as displayed), then fail_json's own exception/failed
    # additions, which only the display layer strips - the raw module
    # result a role registers carries both.
    result.as_h.keys.must_equal(%w[changed dest extract_results gid group handler mode msg owner size src state uid exception failed])
  end

  it "stages a controller-side src: in an ansible-tmp dir and reports that path (issue #2314)" do
    # Ansible's unarchive action plugin never hands the module the path the
    # play wrote: it copies the archive to
    # `<remote_tmp>/ansible-tmp-<...>/source` and the module reports THAT one
    # in src, in msg and in extract_results.cmd. Real stages on a local
    # connection too - cloudalchemy.systemd_exporter's `delegate_to: localhost`
    # unpack of /tmp/systemd_exporter-0.4.0.linux-amd64.tar.gz failed with
    # "failed to unpack <home>/.ansible/tmp/ansible-tmp-<...>/source to /tmp".
    # The executor marks every controller-side src with
    # __original_src_basename; on a local connection the file is still the
    # role's own, so this plugin copies it instead of reading it in place.
    dest = fresh_dest("staged-src-reported")
    src = File.join(TMP_DIR, "traversal.tar.gz")
    home = PluginSpecHelper.tmp_path("unarchive-staged-home")
    FileUtils.mkdir_p(home)

    result = PluginSpecHelper.run("unarchive", {
      "src"                     => src,
      "dest"                    => dest,
      "__original_src_basename" => File.basename(src),
    }, env: {"HOME" => home})

    result["failed"].as_bool.must_equal(true)
    staged = result["src"].as_s
    staged.must_match(/\A#{Regex.escape(home)}\/\.ansible\/tmp\/ansible-tmp-[\d.]+-\d+-\d+\/source\z/)
    result["msg"].as_s.must_equal("failed to unpack #{staged} to #{dest}")
    result["extract_results"]["cmd"].as_a.map(&.as_s).must_include(staged)
    # The role's controller-side archive is not krikri's to consume, and the
    # staging copy real would have removed is removed too.
    File.exists?(src).must_equal(true)
    File.exists?(staged).must_equal(false)
    File.exists?(File.dirname(staged)).must_equal(false)
  end

  it "stages the executor's uploaded scratch copy and consumes it (issue #2314)" do
    # The remote half of the same staging: the executor SCP'd its own copy of
    # a controller-side src: to a scratch path and marked it
    # __cleanup_after_unarchive, so that one is krikri's to move into the
    # ansible-tmp staging dir (and to delete afterwards) rather than copy.
    dest = fresh_dest("staged-src-uploaded")
    uploaded = File.join(TMP_DIR, "uploaded-traversal.tar.gz")
    FileUtils.cp(File.join(TMP_DIR, "traversal.tar.gz"), uploaded)
    home = PluginSpecHelper.tmp_path("unarchive-staged-uploaded-home")
    FileUtils.mkdir_p(home)

    result = PluginSpecHelper.run("unarchive", {
      "src"                       => uploaded,
      "dest"                      => dest,
      "__original_src_basename"   => File.basename(uploaded),
      "__cleanup_after_unarchive" => "true",
    }, env: {"HOME" => home})

    result["failed"].as_bool.must_equal(true)
    staged = result["src"].as_s
    staged.must_match(/\A#{Regex.escape(home)}\/\.ansible\/tmp\/ansible-tmp-[\d.]+-\d+-\d+\/source\z/)
    result["msg"].as_s.must_equal("failed to unpack #{staged} to #{dest}")
    File.exists?(uploaded).must_equal(false)
    File.exists?(staged).must_equal(false)
  end

  it "reports a dest: that is a symlink as the link real add_path_info lstats (issue #2314)" do
    # add_path_info lstat()s the dest PARAM, so a dest: that is a symlink to
    # the unpack directory carries the LINK's mode/size and state "link", not
    # the directory it resolves to.
    target = fresh_dest("symlink-dest-target")
    link = File.join(TMP_DIR, "symlink-dest-link")
    File.delete(link) if File.symlink?(link)
    File.symlink(target, link)

    result = PluginSpecHelper.run("unarchive", {
      "src"  => File.join(TMP_DIR, "traversal.tar.gz"),
      "dest" => link,
    })

    result["failed"].as_bool.must_equal(true)
    result["state"].as_s.must_equal("link")
    result["mode"].as_s.must_equal("0777")
    result["size"].as_i.must_equal(target.bytesize)
  end

  it "fails like real when the requested mode makes a directory member unsearchable for its own children" do
    # bbaassssiiee.wso2db's "Unzip WSO2 API Manager Package" (issue #1818):
    # real applies owner/group/mode per member in listing order, so
    # `mode: u=rw,g=r,o=r` turns the top directory into 0644 and the very
    # next member (its own child) can no longer be lstat()ed - main()'s
    # attribute pass raises OSError into
    # "Unexpected error when accessing exploded file." with the failing
    # member's path and errno. This engine's batched find/chmod hit the
    # same members but reported every chmod stderr line instead.
    #
    # Root bypasses the missing search bit, so this only reproduces
    # unprivileged (same condition as the corpus case).
    skip("needs an unprivileged run: root ignores the search bit") if PluginSpecHelper.running_as_root?
    dest = fresh_dest("zip-searchless-mode-failure")
    src = File.join(TMP_DIR, "searchless.zip")
    result = PluginSpecHelper.run("unarchive", {
      "src"  => src,
      "dest" => dest,
      "mode" => "u=rw,g=r,o=r",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unexpected error when accessing exploded file.")
    # Which member fails is whichever one the archive lists right after
    # the top directory: `pack-1.0/` itself chmods fine, then real's
    # lstat of the NEXT listed member is the one without search
    # permission. zip stores children in readdir order, so that name is
    # host-dependent (Info-ZIP can put LICENSE.txt before repository/),
    # while the parent directory prefix is not - pin the message shape
    # and that prefix rather than one host's member order.
    result["exception"].as_s.must_match(/\A\[Errno 13\] Permission denied: b'#{Regex.escape(dest)}\/pack-1\.0\/[^']+\/?'\z/)
    # The completed extraction's own result rides the fail_json too, and
    # its cmd is real's argv list with the RESOLVED unzip binary.
    result["handler"].as_s.must_equal("ZipArchive")
    result["dest"].as_s.must_equal(dest)
    result["src"].as_s.must_equal(src)
    extract_results = result["extract_results"]
    extract_results["rc"].as_i.must_equal(0)
    cmd = extract_results["cmd"].as_a.map(&.as_s)
    cmd.first.must_match(/\/unzip\z/)
    cmd[1].must_equal("-o")
    cmd.must_include(src)
    cmd.must_include(Path[dest].normalize.to_s)
    # Real's fail_json shape for this site, as the sibling extraction
    # failure above pins it.
    result.as_h.keys.must_equal(%w[changed dest extract_results gid group handler mode msg owner size src state uid exception failed])
  end

  it "reports changed: false on an idempotent rerun (tar --compare based)" do
    dest = fresh_dest("tar-idempotent")
    PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.tar.gz"), "dest" => dest})

    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.tar.gz"), "dest" => dest})

    result["changed"].as_bool.must_equal(false)
  end

  it "extracts with the abspath'd dest but reports dest exactly as given (opsta.etcd, issue #993)" do
    # Real unarchive's main() derives b_dest = os.path.abspath(dest) and
    # hands THAT to the handler, while res_args keeps the raw param - so
    # a role asking for `dest: /usr/bin/` gets tar `-C /usr/bin` (no
    # trailing slash) in extract_results.cmd and "dest": "/usr/bin/" in
    # the very same result. Live-verified against ansible-playbook
    # 2.21.6: `-C /tmp/x` alongside `dest=/tmp/x/`.
    dest = "#{fresh_dest("tar-dest-trailing-slash")}/"
    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.tar.gz"), "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    result["dest"].as_s.must_equal(dest)
    cmd = result["extract_results"]["cmd"].as_a.map(&.as_s)
    cmd[cmd.index!("-C") + 1].must_equal(dest.chomp("/"))
  end

  it "does the same for unzip -d on a zip archive" do
    dest = "#{fresh_dest("zip-dest-trailing-slash")}/"
    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.zip"), "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    result["dest"].as_s.must_equal(dest)
    # extract_results.cmd is real's own argv list (ZipArchive#unarchive),
    # so the -d operand sits where real puts it: last, abspath'd.
    cmd = result["extract_results"]["cmd"].as_a.map(&.as_s)
    cmd[cmd.index!("-d") + 1].must_equal(dest.chomp("/"))
  end

  it "honors extra_opts: ['--strip-components=1'] to flatten a wrapped archive" do
    # Real bug found benchmarking robertdebock.phpmyadmin: extra_opts was
    # entirely unimplemented (silently dropped), so a role unpacking a
    # GitHub-release-style tarball (single top-level wrapper dir) got
    # that wrapper dir preserved instead of stripped - every file the
    # role expected directly under dest/ was actually one level deeper
    # and effectively missing (e.g. dest/index.php never existed).
    dest = fresh_dest("tar-strip-components")
    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "wrapped.tar.gz"), "dest" => dest, "extra_opts" => "--strip-components=1"})

    result["changed"].as_bool.must_equal(true)
    File.exists?(File.join(dest, "myproject-1.0")).must_equal(false)
    File.read(File.join(dest, "index.php")).must_equal("<?php")
  end

  it "honors extra_opts: ['--strip=1'], tar's synonym for --strip-components" do
    # Real bug found benchmarking jobscore.postgresql (round 29938983,
    # issue #2297): its unpack passes `--strip=1`, which GNU tar accepts
    # as --strip-components=1 - and real's files_in_archive lists the
    # archive with the task's own extra_opts plus
    # --show-transformed-names, so Ansible's exploded-attribute pass
    # sees the flattened paths. Only the --strip-components spelling was
    # recognized here, so the member walk kept the still-listed wrapper
    # dir and the whole task died with "Unexpected error when accessing
    # exploded file." the moment owner:/group:/mode: was also given.
    dest = fresh_dest("tar-strip-synonym")
    opts = {"src" => File.join(TMP_DIR, "wrapped.tar.gz"), "dest" => dest, "mode" => "0700"}
    result = PluginSpecHelper.run("unarchive", opts.merge({"extra_opts" => "--strip=1"}))

    result["changed"].as_bool.must_equal(true)
    File.exists?(File.join(dest, "myproject-1.0")).must_equal(false)
    File.read(File.join(dest, "index.php")).must_equal("<?php")
    (File.info(File.join(dest, "index.php")).permissions.value & 0o777).must_equal(0o700)

    result = PluginSpecHelper.run("unarchive", opts.merge({"extra_opts" => "--strip=1"}))
    result["changed"].as_bool.must_equal(false)
  end

  it "honors the separate-value spelling of tar's strip option" do
    # Same issue #2297 fix from the other side: `--strip`/`1` as two
    # extra_opts elements must both strip the member walk AND keep the
    # value out of the positional MEMBER-NAME filter (a literal "1"
    # member matches nothing, silently voiding the whole attribute pass -
    # the 0x0I.elasticsearch shape). GNU tar also accepts any
    # unambiguous abbreviation of the long name, so `--strip-c` counts.
    dest = fresh_dest("tar-strip-synonym-split")
    opts = {"src" => File.join(TMP_DIR, "wrapped.tar.gz"), "dest" => dest, "mode" => "0700"}
    result = PluginSpecHelper.run("unarchive", opts.merge({"extra_opts" => "--strip-c,1"}))

    result["changed"].as_bool.must_equal(true)
    File.exists?(File.join(dest, "myproject-1.0")).must_equal(false)
    File.read(File.join(dest, "index.php")).must_equal("<?php")
    (File.info(File.join(dest, "index.php")).permissions.value & 0o777).must_equal(0o700)
  end

  it "applies mode: only to a member extra_opts: [name] actually extracted, never to un-extracted siblings" do
    # Real bug found benchmarking darkwizard242.hugo and .awsnuke (round
    # 811222/811266): extra_opts: [hugo] is a plain MEMBER NAME (not a
    # tar flag), extracting only "hugo" out of a release tarball that
    # also ships README.md/LICENSE at the top level - Ansible (and
    # this plugin's own extraction step) never touches those other
    # members. apply_dest_attributes' own member list didn't know about
    # this extra_opts shape (only --strip-components: from the 0.9.1049
    # fix above) and still walked the archive's FULL listing, trying to
    # `find` README.md/LICENSE paths that were never extracted - failing
    # the task outright with "No such file or directory" instead of
    # merely being over-broad.
    dest = fresh_dest("tar-extra-opts-member-filter")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(TMP_DIR, "multi_member.tar.gz"),
      "dest"       => dest,
      "mode"       => "0700",
      "extra_opts" => "hugo",
    })

    result["changed"].as_bool.must_equal(true)
    (File.info(File.join(dest, "hugo")).permissions.value & 0o777).must_equal(0o700)
    File.exists?(File.join(dest, "README.md")).must_equal(false)
    File.exists?(File.join(dest, "LICENSE")).must_equal(false)

    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(TMP_DIR, "multi_member.tar.gz"),
      "dest"       => dest,
      "mode"       => "0700",
      "extra_opts" => "hugo",
    })
    result["changed"].as_bool.must_equal(false)
  end

  it "applies mode: to members selected by --wildcards glob operands, not just literal ones" do
    # Real bug found in round 29931816 (igor_nikiforov.etcd, issue #2001):
    # its `extra_opts: ['--strip-components=1', '--wildcards', '*/etcd',
    # '*/etcdctl']` names the members as GLOB PATTERNS, which tar itself
    # resolves while listing and extracting. The attribute pass matched
    # those operands literally, so no member survived the filter, the
    # owner:/group:/mode: pass silently no-oped, and a warm rerun reported
    # ok where real - whose pass walks tar's own filtered listing - applied
    # the attributes and reported changed.
    dest = fresh_dest("tar-extra-opts-wildcards")
    extra_opts = ["--strip-components=1", "--wildcards", "*/index.php"].join(",")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(TMP_DIR, "wrapped.tar.gz"),
      "dest"       => dest,
      "mode"       => "0700",
      "extra_opts" => extra_opts,
    })

    result["changed"].as_bool.must_equal(true)
    File.read(File.join(dest, "index.php")).must_equal("<?php")
    (File.info(File.join(dest, "index.php")).permissions.value & 0o777).must_equal(0o700)

    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(TMP_DIR, "wrapped.tar.gz"),
      "dest"       => dest,
      "mode"       => "0700",
      "extra_opts" => extra_opts,
    })
    result["changed"].as_bool.must_equal(false)
  end

  it "scopes the attribute pass to include:-filtered members" do
    # Real bug found in round 2100210 (alecunsolo.chezmoi): the include:
    # filter applies to the EXTRACTION but the owner:/group:/mode:
    # attribute pass walked the archive's FULL member list, so
    # `find` ran over members that were never extracted (the tarball's
    # LICENSE/README.md/completions) and the task failed with
    # "Failed to set owner under <dest>: find: '<path>': No such file
    # or directory" where Ansible (whose attribute pass walks the same
    # include-filtered handler.files_in_archive) succeeded.
    dest = fresh_dest("tar-include-member-filter")
    result = PluginSpecHelper.run("unarchive", {
      "src"     => File.join(TMP_DIR, "multi_member.tar.gz"),
      "dest"    => dest,
      "mode"    => "0700",
      "include" => "hugo",
    })

    result["changed"].as_bool.must_equal(true)
    (File.info(File.join(dest, "hugo")).permissions.value & 0o777).must_equal(0o700)
    File.exists?(File.join(dest, "README.md")).must_equal(false)
    File.exists?(File.join(dest, "LICENSE")).must_equal(false)
  end

  it "honors extra_opts: when it arrives as a JSON-array-encoded string, not just the comma-joined literal-list form" do
    # Real bug found live-verifying prometheus.prometheus.node_exporter
    # (round 22): `extra_opts:` in that role's own task is a `{{ }}`-
    # TEMPLATED expression (`"{{ _common_binary_unarchive_opts |
    # default(omit, true) }}"`), not a literal YAML list - a literal
    # list gets comma-joined by playbook_parser.cr's own #stringify_
    # value at parse time (the shape every other test in this file
    # passes), but a templated expression that resolves to an array at
    # RUNTIME instead goes through VariableLookup#format_value, which
    # renders an Array as `value.to_json` - a JSON-array string
    # (`["--strip-components=1"]`), a completely different, unhandled
    # text convention. Splitting THAT on "," left one garbage element
    # still wrapped in brackets/quotes, corrupting the `tar` command
    # line so badly that `tar --compare` silently reported no changes
    # and extraction never ran at all - the archive downloaded and
    # passed its checksum check, but nothing was ever unpacked.
    dest = fresh_dest("tar-strip-components-json-array")
    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "wrapped.tar.gz"), "dest" => dest, "extra_opts" => %(["--strip-components=1"])})

    result["changed"].as_bool.must_equal(true)
    File.exists?(File.join(dest, "myproject-1.0")).must_equal(false)
    File.read(File.join(dest, "index.php")).must_equal("<?php")
  end

  it "applies mode: to extracted members even when the strip-components extra_opt arrives in the SPLIT flag/value form" do
    # Real bug found benchmarking 0x0I.elasticsearch (round 1300009):
    # the role's own `extra_opts: [--strip-components, '1']` is the
    # SPLIT form (flag and value as separate list elements - tar accepts
    # both shapes). The member filter treated the non-flag VALUE
    # element ("1") as a positional member NAME, which no archive
    # member matches, so the attribute pass's member list came out
    # empty and the whole chown/chgrp/chmod pass silently no-oped -
    # the extracted tree kept the archive's own uid/gid/mode, and a
    # later `file: state: directory` task in the role had to fix the
    # config dir's ownership, reporting changed: true where Ansible
    # reported ok.
    dest = fresh_dest("tar-strip-components-split-form")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(TMP_DIR, "archive.tar.gz"),
      "dest"       => dest,
      "mode"       => "0700",
      "extra_opts" => %(["--strip-components", "1"]),
    })

    result["changed"].as_bool.must_equal(true)
    File.read(File.join(dest, "a.txt")).must_equal("hello")
    File.read(File.join(dest, "sub", "b.txt")).must_equal("nested")
    (File.info(File.join(dest, "sub")).permissions.value & 0o777).must_equal(0o700)
    (File.info(File.join(dest, "a.txt")).permissions.value & 0o777).must_equal(0o700)
    # The fully-stripped top member transforms to "/" (dir) or "" (file)
    # in tar's own transformed listing, and Ansible's os.path.join(dest,
    # "") puts dest itself on the attribute list - live-verified.
    (File.info(dest).permissions.value & 0o777).must_equal(0o700)
  end

  it "is idempotent on a --strip-components=1 rerun despite tar --compare's own benign warning" do
    # Real bug found benchmarking robertdebock.phpmyadmin: GNU tar
    # --compare always emits a bogus "Cannot stat: No such file or
    # directory" warning (exit code 1) for the stripped-away top-level
    # path whenever --strip-components is used, even when nothing
    # actually differs - a raw exit-code check treats that as "changed"
    # forever. ansible-playbook stays changed: false on an
    # identical rerun (confirmed live) because its own is_unarchived()
    # parses tar's output and explicitly ignores this exact warning
    # pattern.
    dest = fresh_dest("tar-strip-components-idempotent")
    PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "wrapped.tar.gz"), "dest" => dest, "extra_opts" => "--strip-components=1"})

    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "wrapped.tar.gz"), "dest" => dest, "extra_opts" => "--strip-components=1"})

    result["changed"].as_bool.must_equal(false)
  end

  it "still detects a real content change under --strip-components=1" do
    dest = fresh_dest("tar-strip-components-changed")
    PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "wrapped.tar.gz"), "dest" => dest, "extra_opts" => "--strip-components=1"})
    File.write(File.join(dest, "index.php"), "<?php /* tampered */")
    File.utime(Time.utc - 1.hour, Time.utc - 1.hour, File.join(dest, "index.php"))

    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "wrapped.tar.gz"), "dest" => dest, "extra_opts" => "--strip-components=1"})

    result["changed"].as_bool.must_equal(true)
  end

  it "applies mode: to the STRIPPED member paths under --strip-components=1, and never to non-members" do
    # Real bug found benchmarking robertdebock.phpmyadmin (round 810048,
    # a 400-role regression sweep), in TWO acts. The archive's member
    # list is ARCHIVE paths (`tar tf` output); with extra_opts:
    # --strip-components=1 the on-disk layout is dest/<stripped path>.
    # Act 1 (pre-0.9.1044): the mode:/owner:/group: application walked
    # EVERYTHING under dest, so each warm run re-chmod'd files that
    # aren't archive members at all - phpmyadmin's later `file:`/
    # `template:` tasks (a 0750 tmp dir, a 0640 config.inc.php) saw
    # their own carefully-applied modes stomped back to the unarchive
    # task's 0755 on every run and re-fixed them right back, reporting
    # changed: true forever where ansible-playbook's warm rerun
    # (which never touches non-members) stays ok. 0.9.1044 scoped the
    # application to the archive's own member list - but
    # Act 2 (what this spec pins): the member paths were still raw
    # archive paths, so under --strip-components=1 every find start
    # pointed at a directory that doesn't exist on disk
    # (dest/phpMyAdmin-5.2.1-all-languages/...) and the task FAILED
    # outright with "No such file or directory".
    dest = fresh_dest("tar-strip-components-mode-members")
    pre_existing = File.join(dest, "pre-existing.txt")
    File.write(pre_existing, "already here before the archive\n")
    File.chmod(pre_existing, 0o644)

    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(TMP_DIR, "wrapped.tar.gz"),
      "dest"       => dest,
      "mode"       => "0700",
      "extra_opts" => "--strip-components=1",
    })

    result["changed"].as_bool.must_equal(true)
    # Every stripped member got the requested mode...
    (File.info(File.join(dest, "index.php")).permissions.value & 0o777).must_equal(0o700)
    # ...dest itself too (live-verified against ansible-core 2.19.11:
    # the fully-stripped top member transforms to "/" in tar's own
    # transformed listing, and Ansible's os.path.join(dest, "") puts
    # dest on the attribute list - 0.9.1049 briefly pinned this as
    # "never touched", which contradicted ansible-playbook itself),
    # while the non-member sibling was never touched.
    (File.info(dest).permissions.value & 0o777).must_equal(0o700)
    (File.info(pre_existing).permissions.value & 0o777).must_equal(0o644)

    # And the member re-apply stays idempotent on a warm rerun.
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(TMP_DIR, "wrapped.tar.gz"),
      "dest"       => dest,
      "mode"       => "0700",
      "extra_opts" => "--strip-components=1",
    })
    result["changed"].as_bool.must_equal(false)
    (File.info(File.join(dest, "index.php")).permissions.value & 0o777).must_equal(0o700)
  end

  it "skips an exclude: member on the mode walk when --strip-components=1 strips it onto a nonexistent path under dest" do
    # Real bug found benchmarking foi.sing_box (round 5460257): the
    # role's task is `unarchive: {exclude: [LICENSE], extra_opts:
    # [--strip-components=1], mode: 0755}` into /usr/local/bin. tar's
    # --exclude is UNANCHORED, so the wrapper-dir-relative LICENSE
    # member (sing-box-1.14.3-linux-amd64-musl/LICENSE) was never
    # extracted - but the attribute walk's exclude filter matched only
    # full raw member names, LICENSE survived it, got stripped onto
    # /usr/local/bin/LICENSE, and the find-chmod failed the task with
    # "No such file or directory" where ansible-playbook 2.19.11
    # (whose files_in_archive listing reuses the very same --exclude
    # flags) proceeds fine. This is that exact shape; dest must
    # pre-exist (real requires it too, live-verified).
    dest = fresh_dest("tar-strip-exclude-license")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(TMP_DIR, "wrapped_with_license.tar.gz"),
      "dest"       => dest,
      "mode"       => "0700",
      "extra_opts" => "--strip-components=1",
      "exclude"    => "LICENSE",
    })

    result["changed"].as_bool.must_equal(true)
    # The excluded member was neither extracted nor walked...
    File.exists?(File.join(dest, "LICENSE")).must_equal(false)
    # ...while the extracted binary still got the requested mode, and
    # dest itself too (the fully-stripped wrapper dir member lands on
    # the attribute list as dest - same as the sibling
    # tar-strip-components-mode-members spec pins).
    (File.info(File.join(dest, "sing-box")).permissions.value & 0o777).must_equal(0o700)
    (File.info(dest).permissions.value & 0o777).must_equal(0o700)
  end

  it "reports changed: true when an extracted file is modified since the last extraction" do
    dest = fresh_dest("tar-changed")
    PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.tar.gz"), "dest" => dest})
    File.write(File.join(dest, "a.txt"), "tampered")
    # tar --compare only flags a real content change via its own "Mod
    # time differs" line - force a >1s mtime skew so the change reliably
    # crosses tar's one-second mtime granularity, matching
    # ansible-playbook's own TgzArchive#is_unarchived, which has the
    # identical granularity limit (no separate "size differs" signal).
    File.utime(Time.utc - 1.hour, Time.utc - 1.hour, File.join(dest, "a.txt"))

    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.tar.gz"), "dest" => dest})

    result["changed"].as_bool.must_equal(true)
  end

  it "is idempotent on a mode: override rerun despite tar --compare's own Mode differs line" do
    # Real bug found benchmarking prometheus.prometheus.alertmanager round
    # 134: its own unarchive task sets `mode: 0755` (applied recursively
    # to every extracted file, matching ansible-playbook's actual
    # behavior - see this file's header comment) - since the archive's
    # OWN embedded member mode is 0644, `tar --compare` legitimately
    # reports "Mode differs" for those files on every single rerun.
    # Ansible's own TgzArchive#is_unarchived (unarchive.py) explicitly
    # ignores a Mode-differs line whenever mode: was itself given on the
    # task (trusting set_fs_attributes_if_different() to have already
    # applied it) - previously unarchive.cr treated every Mode differs
    # line as meaningful unconditionally, making any mode:-overriding
    # unarchive task permanently non-idempotent.
    dest = fresh_dest("tar-mode-override-idempotent")
    PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.tar.gz"), "dest" => dest, "mode" => "0755"})

    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.tar.gz"), "dest" => dest, "mode" => "0755"})

    result["changed"].as_bool.must_equal(false)
  end

  it "is idempotent on a warm rerun as a non-root user despite tar --compare's own Uid/Gid differs lines" do
    # Real bug found benchmarking juju4.polarproxy (RHEL-family round
    # 60152): its own `unarchive: {mode: '0755', remote_src: true}` task
    # (no owner:/group: given) runs under `become_user:` - a non-root
    # system user. Extracting as a non-root user can never set arbitrary
    # ownership anyway (everything ends up owned by the extracting user
    # regardless of what the archive records), so a Uid/Gid mismatch
    # against the archive's own embedded (unreachable-as-non-root) owner
    # is neither a real change nor fixable. Ansible's own
    # TgzArchive#is_unarchived (unarchive.py) only treats a Uid/Gid-
    # differs line as meaningful when running AS ROOT (`if run_uid == 0
    # and not self.file_args['owner'] and OWNER_DIFF_RE...`) - previously
    # this engine ignored that half of the check and treated every such
    # line as meaningful regardless of the extracting user, making the
    # task permanently non-idempotent for any archive whose embedded
    # owner isn't the extracting user (true of essentially every
    # real-world release tarball). This spec runs as whatever non-root
    # user `crystal spec` itself runs as - skip it if that's ever not
    # true, since the real bug only reproduces as non-root.
    skip "must run as non-root to reproduce/verify this" if PluginSpecHelper.running_as_root?

    dest = fresh_dest("tar-foreign-owner-idempotent")
    PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "foreign_owner.tar.gz"), "dest" => dest, "mode" => "0755"})

    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "foreign_owner.tar.gz"), "dest" => dest, "mode" => "0755"})

    result["changed"].as_bool.must_equal(false)
  end

  it "applies mode: to the extracted top-level folder even when the archive has no directory entries" do
    # Round 5420000 (bilalcaliskan.zookeeper) shape: a tarball whose
    # listing carries only FILES (apache-zookeeper-*.tar.gz has no
    # explicit dir members at all), so the extracted top directory is
    # not itself a member - real's attribute pass covers it anyway via
    # its own `top_folders` walk (unarchive.py, ansible#35426), and
    # this spec pins the same coverage here with mode: (owner:/group:
    # need root to actually differ - the sibling root-only spec below
    # covers those).
    dest = fresh_dest("tar-no-dir-entries-top-mode")
    result = PluginSpecHelper.run("unarchive", {
      "src"  => File.join(TMP_DIR, "no_dir_entries.tar.gz"),
      "dest" => dest,
      "mode" => "0700",
    })

    result["changed"].as_bool.must_equal(true)
    (File.info(File.join(dest, "top")).permissions.value & 0o777).must_equal(0o700)
  end

  it "applies owner:/group: at extraction so a following file: task finds the top dir already right" do
    # The round's exact shape: the role's unarchive names owner:/group:
    # and a later `file: state=directory owner:/group:/mode:` over the
    # extracted top dir must report ok (changed: false) because
    # unarchive already applied them - real chowns that top dir via its
    # own top_folders pass (and passes --owner=/--group= to tar itself),
    # while krikri used to leave the synthesized top dir root-owned, so
    # its file: task reported changed where real reported ok (round
    # 5420000, bilalcaliskan.zookeeper). The requested owner is the
    # NUMERIC uid 4321 (not root): tar synthesizes unlisted intermediate
    # dirs as root anyway, so only a non-root requested owner can
    # actually detect the missing top-folder chown. Needs root to
    # chown to an arbitrary uid at all - skip as non-root, where
    # extraction can't produce the divergence (the sibling mode: spec
    # above covers the same top-folder pass rootlessly).
    skip "must run as root to reproduce the ownership divergence" unless PluginSpecHelper.running_as_root?

    dest = fresh_dest("tar-owner-extraction-top")
    PluginSpecHelper.run("unarchive", {
      "src"   => File.join(TMP_DIR, "no_dir_entries.tar.gz"),
      "dest"  => dest,
      "owner" => "4321",
      "group" => "4321",
    }, umask: 0o022)

    top = File.join(dest, "top")
    # Crystal's File::Info#owner_id/#group_id return the numeric id as a
    # STRING (st_uid.to_s), so compare against the string form - the
    # integer comparison could never pass in the root environment this
    # spec runs in.
    File.info(top).owner_id.must_equal("4321")
    File.info(top).group_id.must_equal("4321")
    File.info(File.join(top, "inner.txt")).owner_id.must_equal("4321")

    # The role's own followup task, verbatim in shape: state=directory
    # owner:/group:/mode: over the extracted top dir, WITHOUT recurse -
    # must already be converged.
    file_result = PluginSpecHelper.run("file", {
      "path"  => top,
      "state" => "directory",
      "owner" => "4321",
      "group" => "4321",
      "mode"  => "0755",
    })
    file_result["changed"].as_bool.must_equal(false)
  end

  it "stays changed: false on a no-owner warm rerun of a no-directory-entries archive" do
    # No owner:/group:/mode: on the task at all - the extraction itself
    # is the only change, and the warm rerun must not re-extract (the
    # archive's embedded 12345:12345 ownership differs from the
    # extracting user's, but that's exactly the Uid/Gid-differs
    # exemption tar_changed? already implements for non-root runs).
    dest = fresh_dest("tar-no-dir-entries-no-owner")
    first = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "no_dir_entries.tar.gz"), "dest" => dest})
    first["changed"].as_bool.must_equal(true)

    second = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "no_dir_entries.tar.gz"), "dest" => dest})
    second["changed"].as_bool.must_equal(false)
  end

  it "extracts a zip archive" do
    dest = fresh_dest("zip-extract")
    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.zip"), "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    result["handler"].as_s.must_equal("ZipArchive")
    File.read(File.join(dest, "src", "a.txt")).must_equal("hello")
  end

  it "reports changed: false on an idempotent zip rerun" do
    dest = fresh_dest("zip-idempotent")
    PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.zip"), "dest" => dest})

    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.zip"), "dest" => dest})

    result["changed"].as_bool.must_equal(false)
  end

  it "reports changed: false on an idempotent zip rerun when a member is a symlink" do
    # Regression: zip_changed? compared a symlink member's DEREFERENCED
    # content (`md5sum < dest_path`, which shell redirection always
    # follows) against the archive's own raw member content (the target
    # path string a zip stores for a symlink entry, e.g. "real.txt") -
    # permanently mismatched even on a byte-correct extraction, so any
    # zip containing a symlink was re-extracted (reported changed: true)
    # on every single run. Found benchmarking robertdebock.sudo_pair's
    # own square/sudo_pair release archive (LICENSE/README symlinked
    # into multiple sub-crate dirs).
    dest = fresh_dest("zip-symlink-idempotent")
    PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "symlink.zip"), "dest" => dest})
    File.symlink?(File.join(dest, "link.txt")).must_equal(true)

    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "symlink.zip"), "dest" => dest})

    result["changed"].as_bool.must_equal(false)
  end

  it "forwards extra_opts to unzip, so -j junks member paths down to basenames" do
    # Regression (issue #1200): extra_opts was documented as tar-only and
    # never reached unzip, so mullholland.rclone's own
    # `extra_opts: [-j, -o]` unpacked the release zip into
    # /tmp/rclone-v<version>-linux-amd64/rclone instead of the /tmp/rclone
    # the role's next `copy: src=/tmp/rclone` task needed - krikri failed
    # that task with "Source /tmp/rclone not found" where ansible-playbook
    # succeeded. Ansible's ZipArchive#unarchive extends `[unzip, '-o']` with
    # extra_opts, so they apply to the extraction itself.
    dest = fresh_dest("zip-extra-opts-junk-paths")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(TMP_DIR, "nested.zip"),
      "dest"       => dest,
      "extra_opts" => "-j,-o",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(File.join(dest, "rclone")).must_equal("binary")
    File.exists?(File.join(dest, "rclone-v1.76.0-linux-amd64")).must_equal(false)
  end

  it "reports changed on a zip rerun whose member mtime diverges from the zip timestamp" do
    # Regression: zip_changed? compared content checksums only, so a
    # second run over an already-extracted dest reported ok even when the
    # extracted file's mtime no longer matches the archive member's
    # timestamp - real ansible 2.19 (ZipArchive#is_unarchived) re-extracts
    # in that case and itemizes it as `.f..t....??`.
    dest = fresh_dest("zip-mtime-changed")
    PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.zip"), "dest" => dest})

    # A time far from any fixture timestamp, valid on any host TZ.
    File.utime(Time.unix(1_500_000_000), Time.unix(1_500_000_000), File.join(dest, "src", "a.txt"))

    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.zip"), "dest" => dest})

    result["changed"].as_bool.must_equal(true)
  end

  it "reports changed: false on a zip rerun whose member mtime matches the zip timestamp" do
    dest = fresh_dest("zip-mtime-equal")
    PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.zip"), "dest" => dest})

    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.zip"), "dest" => dest})

    result["changed"].as_bool.must_equal(false)
  end

  it "reports changed: false on a warm zip rerun of an archive recorded in a DST zone (issue #2367)" do
    # Regression (issue #2367): the zipinfo timestamp was converted with
    # tm_isdst=0 - standard time - so on a host zone that honours DST
    # krikri computed an epoch an hour away from the mtime unzip had
    # written and re-extracted a file real ansible's
    # ZipArchive#is_unarchived calls unchanged (darkwizard242.vagrant's
    # "EL Family | Extract vagrant archive"). Real builds its
    # struct_time with tm_isdst=-1, so mktime resolves the DST-less wall
    # clock with the host's own DST rules; the TZ is pinned for both
    # runs so that resolution is exercised on any host zone.
    dest = fresh_dest("zip-dst-mtime-equal")
    src = File.join(TMP_DIR, "dst.zip")
    PluginSpecHelper.run("unarchive", {"src" => src, "dest" => dest}, env: {"TZ" => "America/New_York"})

    result = PluginSpecHelper.run("unarchive", {"src" => src, "dest" => dest}, env: {"TZ" => "America/New_York"})

    result["changed"].as_bool.must_equal(false)
  end

  it "reports changed when the task's mode: does not resolve to an existing zip member's mode" do
    # Regression (issue #1367): zip_changed? compared mtime and content
    # only, so softasap.sa_loki_promtail's `unarchive: mode: u+rw,g-wx,
    # o-rwx` over a binary its own later task had chmod'd to 0755
    # reported ok under --check, while real ansible's
    # ZipArchive#is_unarchived resolves that symbolic mode against the
    # file's current bits (0740), sees them differ and re-extracts.
    # The member's mtime and content still match here, so only the
    # permission clause can flag it.
    dest = fresh_dest("zip-mode-changed")
    PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.zip"), "dest" => dest})
    mode_before = File.info(File.join(dest, "src", "a.txt")).permissions.value

    result = PluginSpecHelper.run("unarchive", {
      "src"                 => File.join(TMP_DIR, "archive.zip"),
      "dest"                => dest,
      "mode"                => "u+rw,g-wx,o-rwx",
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    (File.info(File.join(dest, "src", "a.txt")).permissions.value).must_equal(mode_before)
  end

  it "reports changed when a zip member's mode drifts from the archive's own recorded mode" do
    # Same is_unarchived clause with no mode: given: real falls back to
    # _permstr_to_octal over the archive's own permission string, so a
    # member the role chmod'd afterwards is re-extracted even though
    # its timestamp and content still match.
    dest = fresh_dest("zip-embedded-mode-changed")
    PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.zip"), "dest" => dest})
    # File.write never sets the execute bit, so 0755 can never match the
    # mode the fixture's `zip` recorded, whatever the umask.
    File.chmod(File.join(dest, "src", "a.txt"), 0o755)

    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.zip"), "dest" => dest})

    result["changed"].as_bool.must_equal(true)
  end

  it "skips entirely when creates: already exists" do
    dest = fresh_dest("creates-skip")
    File.write(File.join(dest, "marker.txt"), "already here")

    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.tar.gz"), "dest" => dest, "creates" => File.join(dest, "marker.txt")})

    result["changed"].as_bool.must_equal(false)
    File.exists?(File.join(dest, "a.txt")).must_equal(false)
  end

  it "skips under check mode with Ansible's gtar message instead of running, extracted or not" do
    # Ansible's unarchive only dry-runs ZIP archives: for the tar family
    # pick_handler's TgzArchive instantiation exits skipped=True under
    # --check ("remote module (...) does not support check mode when
    # using gtar") before the archive is ever read. nabello.install_
    # pecl_php_extension's "Extract PECL PHP xdebug extension" task
    # (round 29903295, issue #1054) showed `skipping:` where this
    # plugin reported ok after really extracting.
    dest = fresh_dest("check-tgz-skip")
    result = PluginSpecHelper.run("unarchive", {
      "src"                 => File.join(TMP_DIR, "archive.tar.gz"),
      "dest"                => dest,
      "_ansible_check_mode" => "true",
    })

    result["skipped"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("remote module (ansible.legacy.unarchive) does not support check mode when using gtar")
    Dir.empty?(dest).must_equal(true)

    # The round's own state: everything already extracted, nothing left
    # to do. Still a skip under --check, never the ok this plugin used
    # to report for it.
    PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.tar.gz"), "dest" => dest})
    result = PluginSpecHelper.run("unarchive", {
      "src"                 => File.join(TMP_DIR, "archive.tar.gz"),
      "dest"                => dest,
      "_ansible_check_mode" => "true",
    })

    result["skipped"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
  end

  it "skips under check mode with the gtar message even when no handler can read the archive" do
    # The check-mode exit fires inside pick_handler BEFORE the "Failed
    # to find handler" failure (TgzArchive.__init__ runs before any
    # can_handle_archive probe), so a garbage src SKIPS under --check
    # where a real run fails.
    dest = fresh_dest("check-garbage-skip")
    garbage = File.join(TMP_DIR, "check-mode-garbage.bin")
    File.write(garbage, "this is not an archive either")

    result = PluginSpecHelper.run("unarchive", {"src" => garbage, "dest" => dest, "_ansible_check_mode" => "true"})

    result["skipped"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("remote module (ansible.legacy.unarchive) does not support check mode when using gtar")
  end

  it "reports a zip's would-change verdict read-only under check mode" do
    # real's check-mode zip path computes `changed = not
    # check_results['unarchived']` and stops there (unarchive.py
    # main()): no extraction, no extract_results key, and the
    # owner/group/mode pass is gated `and not module.check_mode` - a
    # dry run must not mutate anything on disk.
    dest = fresh_dest("check-zip-read-only")
    Dir.mkdir_p(File.join(dest, "src"))
    File.write(File.join(dest, "src", "a.txt"), "stale")
    File.chmod(File.join(dest, "src", "a.txt"), 0o644)

    result = PluginSpecHelper.run("unarchive", {
      "src"                 => File.join(TMP_DIR, "archive.zip"),
      "dest"                => dest,
      "mode"                => "0700",
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    result["extract_results"]?.must_be_nil
    File.read(File.join(dest, "src", "a.txt")).must_equal("stale")
    File.exists?(File.join(dest, "src", "sub", "b.txt")).must_equal(false)
    (File.info(File.join(dest, "src", "a.txt")).permissions.value & 0o777).must_equal(0o644)
  end

  it "excludes a member matching exclude:" do
    dest = fresh_dest("exclude")
    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.tar.gz"), "dest" => dest, "exclude" => "sub/b.txt"})

    result["changed"].as_bool.must_equal(true)
    File.exists?(File.join(dest, "a.txt")).must_equal(true)
    File.exists?(File.join(dest, "sub", "b.txt")).must_equal(false)
  end

  it "excludes a member by a component-boundary SUFFIX of its archive path, like tar's unanchored --exclude" do
    # GNU tar's --exclude matches a pattern against any component
    # boundary of the stored member name, not just the full name:
    # `--exclude=b.txt` excludes `./sub/b.txt` from both extraction and
    # (in real's files_in_archive) the attribute listing. The exclude
    # filter used to anchor against the full raw member name only, so
    # this shape survived the filter - harmless for extraction (tar
    # excluded it itself) but wrong for any walk downstream of the
    # filter, and inconsistent with tar's own view of the archive.
    dest = fresh_dest("exclude-suffix")
    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.tar.gz"), "dest" => dest, "exclude" => "b.txt", "mode" => "0700"})

    result["changed"].as_bool.must_equal(true)
    File.exists?(File.join(dest, "sub", "b.txt")).must_equal(false)
    File.exists?(File.join(dest, "a.txt")).must_equal(true)
    (File.info(File.join(dest, "a.txt")).permissions.value & 0o777).must_equal(0o700)
  end

  it "keeps a Python-repr exclude: string a plain string (never re-parsed into a list)" do
    # ansible-core's native typing requires a template's whole
    # parsed AST to be exactly one output node wrapping one expression,
    # so a value that merely LOOKS like a container - a literal
    # `exclude: "['sub/b.txt']"` string, or a `{% if %}...{% else %}
    # ['sub/b.txt']{% endif %}` block's rendered output - is a plain
    # STRING (live-verified vs ansible-playbook 2.19.11 for the same
    # bug class on apt's name:). A whole-value `{{ list_var }}`
    # container arg arrives as double-quoted JSON (see
    # substitute_task_params's whole-single-span comment), so the
    # single-quote "repair" this spec used to assert was only ever
    # reachable for values that are strings in Ansible. The raw
    # garbage text now reaches tar's --exclude verbatim (exactly what
    # Ansible's comma-split would pass), where its own bracket-
    # pattern wildcard semantics swallow every member - nothing is
    # compared as differing and nothing is extracted, vs the repaired
    # parse that excluded a REAL member Ansible never excluded.
    dest = fresh_dest("exclude-pyrepr")
    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.tar.gz"), "dest" => dest, "exclude" => "['sub/b.txt']"})

    result["changed"].as_bool.must_equal(false)
    Dir.empty?(dest).must_equal(true)
  end

  it "reports the dest error, not the source error, when both src and dest are missing" do
    # Ansible's action plugin stats dest BEFORE anything touches src
    # (unarchive.py: _execute_remote_stat(dest) precedes the transfer and
    # the module's own source check), so the DEST error wins - issue #131.
    # This previously reported "Source ... failed to transfer" instead.
    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "does-not-exist.tar.gz"), "dest" => File.join(TMP_DIR, "no-such-dest-dir")})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("must be an existing dir")
    result["msg"].as_s.wont_include("failed to transfer")
  end

  it "reports the dest error, not a download failure, for an unfetchable URL src" do
    # Issue #1255: a role unarchives a dead URL (HTTP 522) into a missing
    # dest and real ansible reports the dest error - its action plugin
    # stats dest before the module, and the URL is only fetched inside the
    # module (live-verified vs 2.19.11). This previously downloaded first
    # and failed with "Failure downloading ...".
    missing_dest = File.join(TMP_DIR, "url-src-missing-dest")
    FileUtils.rm_rf(missing_dest) if Dir.exists?(missing_dest)

    result = PluginSpecHelper.run("unarchive", {"src" => "#{UNARCHIVE_BASE}/missing.tar.gz", "dest" => missing_dest, "remote_src" => "true"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("dest '#{missing_dest}' must be an existing dir")
  end

  it "fails with a clear message when dest doesn't already exist" do
    missing_dest = File.join(TMP_DIR, "does-not-exist-dir")
    FileUtils.rm_rf(missing_dest) if Dir.exists?(missing_dest)

    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.tar.gz"), "dest" => missing_dest})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("must be an existing dir")
  end

  it "words a missing src the way the module's own remote_src branch does" do
    # smsilva.ansible_oracle_xe (issue #997) unarchives a path its earlier
    # copy: task never placed on the target, with remote_src: yes.
    # unarchive.py's main() only says "Source '<src>' failed to transfer"
    # when remote_src is FALSY (the controller-to-target copy never
    # happened) and "does not exist" otherwise - live-verified vs 2.19.11,
    # including copy: no, which the action plugin rewrites into
    # remote_src: true before the module ever runs.
    dest = fresh_dest("missing-src-wording")
    missing = File.join(TMP_DIR, "missing-src-wording.tar.gz")
    FileUtils.rm_rf(missing) if File.exists?(missing)

    PluginSpecHelper.run("unarchive", {"src" => missing, "dest" => dest, "remote_src" => "true"})["msg"].as_s
      .must_equal("Source '#{missing}' does not exist")
    PluginSpecHelper.run("unarchive", {"src" => missing, "dest" => dest, "copy" => "false"})["msg"].as_s
      .must_equal("Source '#{missing}' does not exist")

    PluginSpecHelper.run("unarchive", {"src" => missing, "dest" => dest, "remote_src" => "false"})["msg"].as_s
      .must_equal("Source '#{missing}' failed to transfer")
    PluginSpecHelper.run("unarchive", {"src" => missing, "dest" => dest, "copy" => "true"})["msg"].as_s
      .must_equal("Source '#{missing}' failed to transfer")
  end

  it "includes the member list when list_files: true" do
    dest = fresh_dest("list-files")
    result = PluginSpecHelper.run("unarchive", {"src" => File.join(TMP_DIR, "archive.tar.gz"), "dest" => dest, "list_files" => "true"})

    # tar member order depends on filesystem readdir order, not a
    # meaningful contract - sorted here so the assertion is about content.
    result["files"].as_a.map(&.as_s).sort!.must_equal(["./", "./a.txt", "./sub/", "./sub/b.txt"])
  end

  it "names an uncompressed tar's handler TarArchive and filters list_files by exclude:" do
    # Real's pick_handler returns the winning CLASS from its fixed handler
    # list, and res_args['files'] is that handler's own files_in_archive -
    # so a plain .tar reports TarArchive (its listing probe carries no
    # compression flag), and a `list_files: true` task's exclude: is
    # missing from the reported members (issue #2650).
    dest = fresh_dest("plain-tar-handler")
    result = PluginSpecHelper.run("unarchive", {
      "src"        => File.join(TMP_DIR, "multi_member.tar"),
      "dest"       => dest,
      "list_files" => "true",
      "exclude"    => "README.md",
    })

    result["changed"].as_bool.must_equal(true)
    result["handler"].as_s.must_equal("TarArchive")
    result["files"].as_a.map(&.as_s).sort!.must_equal(%w[LICENSE hugo])
  end

  it "fetches src: from a URL first when it contains :// (remote_src: true + a URL), Ansible's own documented behavior" do
    # Real bug found benchmarking geerlingguy.node_exporter's own
    # "Download and unarchive node_exporter into temporary location."
    # task (`src: "{{ a_url }}"`, `remote_src: true`). This class's own
    # doc comment previously (wrongly) claimed remote_src: "has no
    # effect" - Ansible's unarchive module explicitly documents
    # fetching src: first when it contains "://". Previously src: went
    # straight to a local-file-path existence check, always false for
    # a URL, failing outright with "Source ... failed to transfer" even
    # though the URL was perfectly reachable.
    dest = fresh_dest("url-src")
    result = PluginSpecHelper.run("unarchive", {"src" => "#{UNARCHIVE_BASE}/archive.tar.gz", "dest" => dest, "remote_src" => "true"})

    result["changed"].as_bool.must_equal(true)
    File.read(File.join(dest, "a.txt")).must_equal("hello")
    File.read(File.join(dest, "sub", "b.txt")).must_equal("nested")
  end

  it "follows a redirect when fetching src: from a URL" do
    dest = fresh_dest("url-src-redirect")
    result = PluginSpecHelper.run("unarchive", {"src" => "#{UNARCHIVE_BASE}/redirect.tar.gz", "dest" => dest, "remote_src" => "true"})

    result["changed"].as_bool.must_equal(true)
    File.read(File.join(dest, "a.txt")).must_equal("hello")
  end

  it "fails a refused-connection URL src with unarchive.py's fetch_file wording" do
    # Live-verified against ansible-core 2.19.11: fetch_file fails with
    # "Failure downloading <url>, <info['msg']>" where info['msg'] is
    # fetch_url's own URLError text - not a "Source ... failed to
    # transfer" wrap of the socket layer's own message.
    dest = fresh_dest("url-src-refused")
    closed_server = TCPServer.new("127.0.0.1", 0)
    closed_port = closed_server.local_address.port
    closed_server.close
    url = "http://127.0.0.1:#{closed_port}/x.tar.gz"

    result = PluginSpecHelper.run("unarchive", {"src" => url, "dest" => dest, "remote_src" => "true"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failure downloading #{url}, Request failed: <urlopen error [Errno 111] Connection refused>")
  end

  it "fails a 404 URL src with fetch_url's HTTPError text inside fetch_file's message" do
    dest = fresh_dest("url-src-404")
    url = "#{UNARCHIVE_BASE}/missing.tar.gz"

    result = PluginSpecHelper.run("unarchive", {"src" => url, "dest" => dest, "remote_src" => "true"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_match(/\AFailure downloading #{Regex.escape(url)}, HTTP Error 404: /)
  end

  it "fails a URL src with a newline in its path with fetch_url's control-character text" do
    # Templating accidents in roles put newlines inside download URLs;
    # Python refuses such a request target before connecting and
    # fetch_url folds that into "Failure downloading <url>, <msg>" with
    # the path shown as Python repr (the newline as literal \n). Before
    # the preflight-style gate this surfaced Crystal's own ArgumentError
    # ("Invalid HTTP resource: ...") instead.
    dest = fresh_dest("url-src-newline")
    url = "https://dl.google.com/go/go1.27.3\ntime X\n.linux-amd64.tar.gz"

    result = PluginSpecHelper.run("unarchive", {"src" => url, "dest" => dest, "remote_src" => "true"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failure downloading #{url}, An unknown error occurred: URL can't contain control characters. '/go/go1.27.3\\ntime X\\n.linux-amd64.tar.gz' (found at least '\\n')")
  end

  it "fails a URL src with a space in its path with fetch_url's control-character text" do
    dest = fresh_dest("url-src-space")
    url = "http://127.0.0.1:1/a b.tar.gz"

    result = PluginSpecHelper.run("unarchive", {"src" => url, "dest" => dest, "remote_src" => "true"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failure downloading #{url}, An unknown error occurred: URL can't contain control characters. '/a b.tar.gz' (found at least ' ')")
  end

  it "fails with a clear message when src or dest is missing" do
    result = PluginSpecHelper.run("unarchive", {"dest" => TMP_DIR})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("src")
  end

  it "fails when include: and exclude: are both given (Ansible's mutually_exclusive)" do
    result = PluginSpecHelper.run("unarchive", {"src" => "irrelevant.tar.gz", "dest" => TMP_DIR, "include" => "a", "exclude" => "b"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: include|exclude")
  end

  it "fails on a non-archive src with Ansible's no-handler-found message head" do
    # pick_handler (unarchive.py) composes 'Failed to find handler for
    # "<src>". Make sure the required command to extract the file is
    # installed.\n<reasons>' - the reasons are the per-handler probe
    # failures de-duplicated (2.14+ collects them into a Python set whose
    # ordering shuffles run to run, so real-vs-real ordering is not
    # comparable; the handler order with duplicates dropped is the
    # stable replica).
    not_archive = File.join(TMP_DIR, "not-an-archive.txt")
    File.write(not_archive, "this is not an archive")

    result = PluginSpecHelper.run("unarchive", {"src" => not_archive, "dest" => fresh_dest("no-handler")})

    result["failed"].as_bool.must_equal(true)
    msg = result["msg"].as_s
    lines = msg.split("\n")
    lines.first.must_equal(%(Failed to find handler for "#{not_archive}". Make sure the required command to extract the file is installed.))
    # Test hosts carry unzip + zipinfo + tar (the zip half of this suite
    # needs them) and no gtar: ZipZ's duplicate unzip reason dedups away,
    # leaving the unzip probe's first (ZipArchive comes first in handler
    # order), then one 'Unable to list files in the archive' reason per
    # tar-family flag (-z, none, -j, -J, zstd), each with its own tool's
    # stderr. The captured stderr is multi-line, so reason boundaries
    # are counted, not lines.
    lines[1].must_match(/\ACommand ".*unzip" could not handle archive: /)
    msg.scan("could not handle archive: ").size.must_equal(6)
    msg.scan(/Command "[^"]*\/tar" could not handle archive: Unable to list files in the archive: /).size.must_equal(5)
  end

  it "warns on a relative dest whenever the module runs, even on a failure" do
    # Real ansible's unarchive module main() warns ("Relative destination
    # path '...' was resolved to absolute path '...'") on every module
    # result - the handler-lookup failure included - while the
    # action-plugin gates never produce it (the module never runs there).
    dir = PluginSpecHelper.tmp_path("unarchive-relative-dest-warn")
    FileUtils.mkdir_p(dir)
    not_archive = File.join(TMP_DIR, "not-an-archive.txt")
    File.write(not_archive, "this is not an archive")

    result = PluginSpecHelper.run("unarchive", {"src" => not_archive, "dest" => "."}, chdir: dir)

    result["failed"].as_bool.must_equal(true)
    result["warnings"].as_a.map(&.as_s).must_equal(
      ["Relative destination path '.' was resolved to absolute path '#{dir}'."])
  end

  it "warns on a relative dest when the module's missing-src check fails" do
    # main() warns before its src check, so a remote_src source that does
    # not exist still carries the relative-dest warning (issue #3177).
    dir = PluginSpecHelper.tmp_path("unarchive-relative-dest-missing-src")
    FileUtils.mkdir_p(dir)
    missing = File.join(TMP_DIR, "missing-src-relative-dest.tar.gz")

    result = PluginSpecHelper.run("unarchive", {"src" => missing, "dest" => ".", "remote_src" => "true"}, chdir: dir)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Source '#{missing}' does not exist")
    result["warnings"].as_a.map(&.as_s).must_equal(
      ["Relative destination path '.' was resolved to absolute path '#{dir}'."])
  end

  it "warns on a relative dest when the module's URL fetch fails" do
    # The warning precedes fetch_file() in main(), so a failed download
    # still carries it.
    dir = PluginSpecHelper.tmp_path("unarchive-relative-dest-url-fail")
    FileUtils.mkdir_p(dir)
    closed_server = TCPServer.new("127.0.0.1", 0)
    closed_port = closed_server.local_address.port
    closed_server.close
    url = "http://127.0.0.1:#{closed_port}/x.tar.gz"

    result = PluginSpecHelper.run("unarchive", {"src" => url, "dest" => ".", "remote_src" => "true"}, chdir: dir)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failure downloading #{url}, Request failed: <urlopen error [Errno 111] Connection refused>")
    result["warnings"].as_a.map(&.as_s).must_equal(
      ["Relative destination path '.' was resolved to absolute path '#{dir}'."])
  end

  it "does not warn when dest is absolute" do
    not_archive = File.join(TMP_DIR, "not-an-archive.txt")
    File.write(not_archive, "this is not an archive")

    result = PluginSpecHelper.run("unarchive", {"src" => not_archive, "dest" => fresh_dest("abs-dest-no-warn")})

    result["failed"].as_bool.must_equal(true)
    result["warnings"]?.must_be_nil
  end

  it "reports the resolved path without a trailing slash, like os.path.abspath" do
    # Real's warning interpolates b_dest = os.path.abspath(dest), and
    # abspath normalizes away a trailing slash. Found via issue #1830's
    # `dest: files/packs/`, where this engine printed ".../files/packs/"
    # while ansible printed ".../files/packs".
    dir = PluginSpecHelper.tmp_path("unarchive-relative-dest-slash")
    FileUtils.mkdir_p(File.join(dir, "sub"))
    not_archive = File.join(TMP_DIR, "not-an-archive.txt")
    File.write(not_archive, "this is not an archive")

    result = PluginSpecHelper.run("unarchive", {"src" => not_archive, "dest" => "sub/"}, chdir: dir)

    result["failed"].as_bool.must_equal(true)
    result["warnings"].as_a.map(&.as_s).must_equal(
      ["Relative destination path 'sub/' was resolved to absolute path '#{File.join(dir, "sub")}'."])
  end
end

# Ansible's unarchive action plugin raises its missing-dest AnsibleActionFail
# BEFORE any transfer, and that exception escapes the executor's attempt loop
# entirely (task_executor.py converts it to a result only outside the
# for-attempt loop): one run, no FAILED - RETRYING lines, and a registered
# result with NO attempts key (issue #131, live-verified vs 2.19.11 - the
# module-level source failure in the same shape IS retried, attempts=3).
describe "unarchive missing dest is not retried" do
  it "fails once with the dest error, no retrying and no attempts key" do
    playbook = File.tempname("unarchive-retry", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: unarchive into a missing dir with retries
            unarchive:
              src: /nonexistent/krikri_repro.tar.gz
              dest: /nonexistent_krikri_repro_test_dir
              remote_src: yes
            register: res
            retries: 3
            delay: 0
            until: res is succeeded
            ignore_errors: true
          - debug:
              msg: "attempts={{ res.attempts | default('none') }} failed={{ res.failed | default(false) }}"
      YAML
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    status.success?.must_equal(true)
    out = output.to_s

    # The dest error, not the source error, and only ONE failure - no
    # FAILED - RETRYING lines (the old bug retried the action failure
    # three times before reporting the wrong, source-side message).
    out.must_include("must be an existing dir")
    out.wont_include("failed to transfer")
    out.wont_include("RETRYING")

    # Ansible's registered shape: failed=True with NO attempts key.
    out.must_include("attempts=none failed=True")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end
end
