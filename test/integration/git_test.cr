require "../minitest_helper"

# All of these specs clone from a throwaway local git repository (created
# fresh in spec/tmp for each example that needs a fixture), never touching
# a network or a real remote - fully safe to run repeatedly.

# The classic suite pre-created a shared spec/tmp in before_suite; the
# minitest suite gives every test its own tmp_path subtree instead.
private def tmp_path(name : String) : String
  PluginSpecHelper.tmp_path(name)
end

private def run!(command : String)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run("/bin/sh", ["-c", command], output: stdout, error: stderr)
  return if status.success?
  # Keep the child's output: discarding it made a genuine breakage
  # (issue #1190's PATH window, which surfaced here as "command failed"
  # with no reason) undiagnosable from a suite log.
  raise "command failed: #{command}\n--- stdout ---\n#{stdout}--- stderr ---\n#{stderr}"
end

# Builds a small local repo with two commits on `main`, a "v1" tag on the
# first commit, and a "feature" branch with a third commit - enough to
# exercise clone, update, and version: (branch/tag/sha) checkout.
private def build_fixture_repo(path : String) : Hash(String, String)
  `rm -rf #{path}`
  Dir.mkdir_p(path)
  run!("cd #{path} && git init -q -b main")
  # A host whose global config sets commit.gpgsign would sign these fixture
  # commits, so `git verify-commit` succeeds on them and verify_commit: has
  # nothing to reject. Pin both signing knobs to the fixture itself so every
  # commit here is unsigned no matter how the developer's git is configured.
  run!("cd #{path} && git config user.email test@example.com && git config user.name Test " \
       "&& git config commit.gpgsign false && git config tag.gpgsign false")
  run!("cd #{path} && echo one > file.txt && git add file.txt && git commit -q -m 'commit 1'")
  run!("cd #{path} && git tag v1")
  # An ANNOTATED tag (-a/-m) is a real, distinct git object from the
  # commit it points to - `git rev-parse v1-annotated` returns the tag
  # OBJECT's own SHA, not the commit's, unlike a lightweight tag like
  # v1 above (where rev-parse already returns the commit SHA directly).
  run!("cd #{path} && git tag -a v1-annotated -m 'annotated tag'")
  first_sha = `cd #{path} && git rev-parse HEAD`.strip

  run!("cd #{path} && echo two > file.txt && git commit -q -am 'commit 2'")
  second_sha = `cd #{path} && git rev-parse HEAD`.strip

  run!("cd #{path} && git checkout -q -b feature")
  run!("cd #{path} && echo three > file.txt && git commit -q -am 'commit 3 on feature'")
  run!("cd #{path} && git checkout -q main")

  {"first_sha" => first_sha, "second_sha" => second_sha}
end

# Newer git blocks the file:// protocol for submodule operations by default
# (CVE-2022-39253 hardening); these per-invocation config env vars re-enable
# it for the plugin's own git calls without touching any global git config.
private FILE_PROTOCOL_ENV = %({"GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "protocol.file.allow", "GIT_CONFIG_VALUE_0": "always"})

# Builds the fixture repo plus a separate sub repo added to it as a
# submodule (pinned at sub's current tip). The sub repo uses branch
# `master` so track_submodules:'s hardcoded <remote>/master comparison
# (mirroring Ansible) resolves.
private def build_submodule_fixture(main_path : String, sub_path : String) : Nil
  build_fixture_repo(main_path)
  `rm -rf #{sub_path}`
  Dir.mkdir_p(sub_path)
  run!("cd #{sub_path} && git init -q -b master")
  run!("cd #{sub_path} && git config user.email test@example.com && git config user.name Test " \
       "&& git config commit.gpgsign false && git config tag.gpgsign false")
  run!("cd #{sub_path} && echo one > sub.txt && git add sub.txt && git commit -q -m 'sub commit 1'")
  run!("cd #{main_path} && git -c protocol.file.allow=always submodule add file://#{sub_path} sub")
  run!("cd #{main_path} && git commit -q -m 'add submodule'")
end

private def gpg_available? : Bool
  Process.run("gpg", ["--version"],
    output: Process::Redirect::Close, error: Process::Redirect::Close).success?
rescue File::NotFoundError
  false
end

# A throwaway keyring per fixture: the host's own keyring is neither
# hermetic nor present on every machine that runs the suite.
private def gpg_fixture_home(name : String) : String
  home = tmp_path(name)
  Dir.mkdir_p(home)
  File.chmod(home, 0o700)
  home
end

private def gpg_generate_key(home : String, uid : String) : String?
  ok = Process.run("gpg", ["--batch", "--pinentry-mode", "loopback", "--passphrase", "",
                           "--quick-generate-key", uid, "ed25519", "sign", "never"],
    output: Process::Redirect::Close, error: Process::Redirect::Close,
    env: {"GNUPGHOME" => home}).success?
  return nil unless ok
  listing = IO::Memory.new
  Process.run("gpg", ["--list-keys", "--with-colons", uid], output: listing,
    error: Process::Redirect::Close, env: {"GNUPGHOME" => home})
  listing.to_s.each_line do |line|
    fields = line.chomp.split(':')
    return fields[9] if fields.size > 9 && fields[0] == "fpr"
  end
  nil
end

# A repo whose tag and first commit are signed by `home`'s key and whose
# tip commit is unsigned, so verify_commit: covers both directions.
private def build_signed_fixture_repo(path : String, home : String, fingerprint : String) : Nil
  `rm -rf #{path}`
  Dir.mkdir_p(path)
  run!("cd #{path} && git init -q -b main")
  run!("cd #{path} && git config user.email test@example.com && git config user.name Test " \
       "&& git config commit.gpgsign false && git config tag.gpgsign false " \
       "&& git config user.signingkey #{fingerprint}")
  run!("cd #{path} && echo signed > signed.txt && git add signed.txt && " \
       "GNUPGHOME=#{home} git commit -q -S -m 'signed commit'")
  run!("cd #{path} && GNUPGHOME=#{home} git tag -s -a signed-tag -m 'signed tag'")
  run!("cd #{path} && echo two > unsigned.txt && git add unsigned.txt && git commit -q -m 'unsigned commit'")
end

describe "git plugin" do
  it "reports git's own failure when dest sits under an unreadable directory" do
    repo = tmp_path("git-fixture-unreadable")
    build_fixture_repo(repo)
    locked = tmp_path("git-locked-parent")
    Dir.mkdir_p(locked)
    File.chmod(locked, 0o000)
    begin
      if LibC.getuid != 0
        result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => File.join(locked, "sub", "dest")})
        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.includes?("could not create leading directories").must_equal(true)
        result["msg"].as_s.includes?("Unable to get file info").must_equal(false)
      end
    ensure
      File.chmod(locked, 0o755)
    end
  end

  it "clones a fresh repository" do
    repo = tmp_path("git-fixture-clone")
    build_fixture_repo(repo)
    dest = tmp_path("git-clone-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    Dir.exists?(File.join(dest, ".git")).must_equal(true)
    File.read(File.join(dest, "file.txt")).strip.must_equal("two")
  end

  it "checks out a specific tag when version: is given" do
    repo = tmp_path("git-fixture-tag")
    build_fixture_repo(repo)
    dest = tmp_path("git-clone-tag-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "v1"})

    result["changed"].as_bool.must_equal(true)
    File.read(File.join(dest, "file.txt")).strip.must_equal("one")
  end

  it "is idempotent (changed: false on a second identical run) when version: is an ANNOTATED tag" do
    # Real bug: resolve_ref's `git rev-parse <ref>` returned an
    # ANNOTATED tag's own object SHA rather than the commit it points
    # to, which never equaled #current_commit's `rev-parse HEAD` (always
    # a real commit SHA) - #update_repo's `target == before` idempotency
    # check never matched, so a second run always re-checked-out the
    # same commit and reported changed: true, never converging. Found
    # benchmarking robertdebock.earlyoom's own `version: v1.6` (an
    # annotated tag upstream).
    repo = tmp_path("git-fixture-annotated-tag")
    build_fixture_repo(repo)
    dest = tmp_path("git-clone-annotated-tag-dest")
    `rm -rf #{dest}`

    first = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "v1-annotated"})
    first["changed"].as_bool.must_equal(true)

    second = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "v1-annotated"})
    second["changed"].as_bool.must_equal(false)
  end

  it "does not clone in check mode" do
    repo = tmp_path("git-fixture-check-mode")
    build_fixture_repo(repo)
    dest = tmp_path("git-clone-check-mode-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    Dir.exists?(dest).must_equal(false)
  end

  # git.py's get_diff() builds the module's own diff text only in --diff
  # mode, and a clone's result carries no `before`: the payload names the
  # commit that would be checked out, which Ansible's callback prints as a
  # bare line between the TASK banner and changed: (issue #2083).
  it "reports the clone's commit as diff.prepared in check mode with --diff" do
    repo = tmp_path("git-fixture-clone-diff")
    shas = build_fixture_repo(repo)
    dest = tmp_path("git-clone-diff-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest,
                                          "_ansible_check_mode" => "true", "_ansible_diff" => "true"})

    result["diff"]["prepared"].as_s.must_equal(">> Newly checked out #{shas["second_sha"]}")
    Dir.exists?(dest).must_equal(false)
  end

  it "reports no diff for a check-mode clone without --diff" do
    repo = tmp_path("git-fixture-clone-nodiff")
    build_fixture_repo(repo)
    dest = tmp_path("git-clone-nodiff-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "_ansible_check_mode" => "true"})

    result["diff"]?.must_be_nil
  end

  # The update path's payload is git's own diff text: git.py fetches the
  # target commit first (in check mode too), then diffs before..after.
  it "reports the commit diff as diff.prepared for a check-mode update with --diff" do
    repo = tmp_path("git-fixture-update-diff")
    build_fixture_repo(repo)
    dest = tmp_path("git-update-diff-dest")
    `rm -rf #{dest}`
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "v1"})

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "main",
                                          "_ansible_check_mode" => "true", "_ansible_diff" => "true"})

    prepared = result["diff"]["prepared"].as_s
    prepared.must_include("diff --git a/file.txt b/file.txt")
    prepared.must_include("-one")
    prepared.must_include("+two")
    File.read(File.join(dest, "file.txt")).strip.must_equal("one")
  end

  # git.py runs every get_remote_head ls-remote with check_rc=True, so an
  # unreachable remote fails with git's own stderr as msg plus
  # cmd/rc/stdout/stderr - never krikri's own "Could not determine remote
  # revision" wording (#1431: a check-mode clone of an ssh repo whose host
  # key was unknown reported only that).
  it "fails a check-mode clone of an unreachable repo with git's own output" do
    repo = tmp_path("git-missing-repo")
    dest = tmp_path("git-missing-repo-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "_ansible_check_mode" => "true"})

    result["failed"].as_bool.must_equal(true)
    result["rc"].as_i.must_equal(128)
    result["msg"].as_s.must_include("does not appear to be a git repository")
    result["msg"].as_s.must_equal(result["stderr"].as_s.rstrip)
    result["cmd"].as_s.must_include("ls-remote")
    result["cmd"].as_s.must_include("-h HEAD")
    result["stdout"].as_s.must_equal("")
    result["stderr_lines"].as_a.last.as_s.must_equal("and the repository exists.")
  end

  # The other half of git.py's failure shape: a reachable remote with no
  # matching refs exits 0 with empty output, and the "Could not determine"
  # fail_json still carries rc/stdout/stderr.
  it "reports the remote probe's rc and output when no revision matches" do
    repo = tmp_path("git-empty-repo")
    Dir.mkdir_p(repo)
    run!("cd #{repo} && git init -q -b main")
    dest = tmp_path("git-empty-repo-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "_ansible_check_mode" => "true"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Could not determine remote revision for HEAD")
    result["rc"].as_i.must_equal(0)
    result["stdout"].as_s.must_equal("")
    result["stderr"].as_s.must_equal("")
  end

  it "reports no change when the repo is already up to date" do
    repo = tmp_path("git-fixture-uptodate")
    build_fixture_repo(repo)
    dest = tmp_path("git-uptodate-dest")
    `rm -rf #{dest}`
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result["changed"].as_bool.must_equal(false)
    # git.py's success result carries no msg at all (only a local-mods
    # reset books one) and the update path always names remote_url_changed.
    result["msg"]?.must_be_nil
    result["remote_url_changed"].as_bool.must_equal(false)
  end

  it "updates to a new commit pushed to the source repo" do
    repo = tmp_path("git-fixture-update")
    shas = build_fixture_repo(repo)
    dest = tmp_path("git-update-dest")
    `rm -rf #{dest}`
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "v1"})
    File.read(File.join(dest, "file.txt")).strip.must_equal("one")

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "main"})

    result["changed"].as_bool.must_equal(true)
    result["after"].as_s.must_equal(shas["second_sha"])
    File.read(File.join(dest, "file.txt")).strip.must_equal("two")
  end

  it "switches to a different branch on update" do
    repo = tmp_path("git-fixture-branch")
    build_fixture_repo(repo)
    dest = tmp_path("git-branch-dest")
    `rm -rf #{dest}`
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "main"})

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "feature"})

    result["changed"].as_bool.must_equal(true)
    File.read(File.join(dest, "file.txt")).strip.must_equal("three")
  end

  it "does not update in check mode" do
    repo = tmp_path("git-fixture-update-check-mode")
    build_fixture_repo(repo)
    dest = tmp_path("git-update-check-mode-dest")
    `rm -rf #{dest}`
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "v1"})

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "main", "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    File.read(File.join(dest, "file.txt")).strip.must_equal("one")
  end

  it "does not fetch/update when update: no" do
    repo = tmp_path("git-fixture-noupdate")
    build_fixture_repo(repo)
    dest = tmp_path("git-noupdate-dest")
    `rm -rf #{dest}`
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "v1"})

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "main", "update" => "no"})

    result["changed"].as_bool.must_equal(false)
    File.read(File.join(dest, "file.txt")).strip.must_equal("one")
  end

  it "checks out a tag correctly when depth: is also given (shallow clone)" do
    # Real bug found benchmarking buluma.netdata (round 156): `clone`
    # shallow-cloned only the default branch's tip (`git clone --depth
    # N <repo>`) and then tried `git checkout <version>` against that
    # limited history - a tag/branch other than the default branch's
    # current tip was never fetched at all, failing with "pathspec
    # '<version>' did not match any file(s) known to git", while
    # ansible-playbook succeeded (its own git module fetches a targeted
    # refspec for the requested ref at the given depth instead of just
    # shallow-cloning the default branch). v1 here is NOT on main's
    # current tip (main has since moved to "commit 2") - exactly the
    # shape that reproduces the bug.
    repo = tmp_path("git-fixture-tag-depth")
    build_fixture_repo(repo)
    dest = tmp_path("git-clone-tag-depth-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "v1", "depth" => "1"})

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    # git.py's clone() takes the --depth --branch path for a tag, so
    # neither engine has got anything to warn about here - pinning that
    # separately from the sha case guards against the warning ever being
    # attached unconditionally.
    result["warnings"]?.must_be_nil
    File.read(File.join(dest, "file.txt")).strip.must_equal("one")
  end

  it "falls back to a full clone + checkout when depth: is given but version: is a commit sha (not directly fetchable)" do
    repo = tmp_path("git-fixture-sha-depth")
    shas = build_fixture_repo(repo)
    dest = tmp_path("git-clone-sha-depth-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => shas["first_sha"], "depth" => "1"})

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    # Issue #279 (baztian.git role): on this same input real ansible ends
    # the task output with
    # [WARNING]: Ignoring depth argument. Shallow clones are only available
    # for HEAD, branches, tags or in combination with refspec.
    # - the warning is collected on the module before its full clone, so
    # the succeeding checkout's result still carries it; krikri used to
    # print nothing at all.
    result["warnings"].as_a.map(&.as_s).must_equal([
      "Ignoring depth argument. Shallow clones are only available for HEAD, branches, tags or in combination with refspec.",
    ])
    File.read(File.join(dest, "file.txt")).strip.must_equal("one")

    # The second run takes the update path over the existing repo, where
    # git.py's fetch() under depth: (and a sha version) falls back to a
    # full fetch with NO module.warn call at all - the collected warning
    # exists only on the fresh clone's result, and repeating it here would
    # itself be a divergence.
    second = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => shas["first_sha"], "depth" => "1"})
    second["changed"].as_bool.must_equal(false)
    second["warnings"]?.must_be_nil
  end

  it "fails the warm run over a shallow tag clone like ansible's unreadable head ref (issue #1828)" do
    # A tag clone lands with a detached HEAD and no
    # refs/remotes/origin/HEAD. Real's get_head_branch() reads that file
    # and crashes on head_splitter()'s None, so the module dies before the
    # fetch; krikri skipped the refspec and reported "Already up to date".
    repo = tmp_path("git-fixture-tag-depth-warm")
    build_fixture_repo(repo)
    dest = tmp_path("git-clone-tag-depth-warm-dest")
    `rm -rf #{dest}`

    first = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "v1", "depth" => "1"})
    first["changed"].as_bool.must_equal(true)
    falsey?(first["failed"]?.try(&.as_bool)).must_equal(true)

    second = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "v1", "depth" => "1"})

    second["failed"].as_bool.must_equal(true)
    second["changed"].as_bool.must_equal(false)
    second["msg"].as_s.must_equal("Task failed: Module failed: 'NoneType' object has no attribute 'startswith'")
    second["_ansible_module_exception"].as_bool.must_equal(true)
  end

  it "fails the warm run over a bare clone with depth like ansible's unreadable head ref (issue #2084)" do
    # git.py's fetch() is the one get_head_branch() caller that omits
    # bare=, so over a bare checkout it reads <dest>/.git/HEAD - a path a
    # bare clone never creates - and dies on head_splitter()'s None.
    # krikri read the bare HEAD at <dest>/HEAD, fetched, and reported
    # "Already up to date" where real ansible failed the task.
    repo = tmp_path("git-fixture-bare-depth-warm")
    build_fixture_repo(repo)
    dest = tmp_path("git-bare-depth-warm-dest")
    `rm -rf #{dest}`
    params = {"repo" => repo, "dest" => dest, "bare" => "yes", "depth" => "28", "remote" => "wibhes"}

    first = PluginSpecHelper.run("git", params)
    first["changed"].as_bool.must_equal(true)
    falsey?(first["failed"]?.try(&.as_bool)).must_equal(true)

    # --diff makes git.py's get_diff() hand back the first checkout's
    # payload, which the callback prints above the changed line.
    first_diff = PluginSpecHelper.run("git", {"repo" => repo, "dest" => tmp_path("git-bare-diff-dest"),
                                              "bare" => "yes", "depth" => "28", "remote" => "wibhes",
                                              "_ansible_diff" => "true"})
    first_diff["changed"].as_bool.must_equal(true)
    first_diff["diff"]["prepared"].as_s.must_match(/\A>> Newly checked out [0-9a-f]{40}\z/)

    second = PluginSpecHelper.run("git", params)

    second["failed"].as_bool.must_equal(true)
    second["changed"].as_bool.must_equal(false)
    second["msg"].as_s.must_equal("Task failed: Module failed: 'NoneType' object has no attribute 'startswith'")
    second["_ansible_module_exception"].as_bool.must_equal(true)
    # The crash happens before get_diff(), so real's result carries none.
    second["diff"]?.must_be_nil
  end

  it "fails with a clear message for an unresolvable version" do
    repo = tmp_path("git-fixture-badversion")
    build_fixture_repo(repo)
    dest = tmp_path("git-badversion-dest")
    `rm -rf #{dest}`
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "does-not-exist"})

    result["failed"].as_bool.must_equal(true)
  end

  it "fails with a clear message when repo or dest is missing" do
    result = PluginSpecHelper.run("git", {"dest" => tmp_path("whatever")})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("repo")
  end
end

private def write_exec_shim(path : String, log : String, accept_version_probe : Bool = false) : Nil
  probe_guard = accept_version_probe ? %([ "$2" = "-V" ] && exit 0 || true\n) : ""
  # A -V probe (accept_newhostkey's ssh support check) exits 0 without
  # logging; a real transport invocation is logged and then fails, since a
  # fake ssh can never complete a real clone.
  File.write(path, "#!/bin/sh\n#{probe_guard}echo \"$@\" >> #{log}\nexit 1\n")
  File.chmod(path, 0o755)
end

describe "git plugin param coverage" do
  it "fails when dest is missing but clone is allowed" do
    repo = tmp_path("git-fixture-nodest")
    build_fixture_repo(repo)

    result = PluginSpecHelper.run("git", {"repo" => repo})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("destination directory")
  end

  it "supports clone: no by reporting the remote head without touching dest" do
    repo = tmp_path("git-fixture-cloneno")
    shas = build_fixture_repo(repo)
    dest = tmp_path("git-cloneno-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "clone" => "no", "update" => "no"})

    result["changed"].as_bool.must_equal(true)
    Dir.exists?(dest).must_equal(false)
    result["after"].as_s.must_equal(shas["second_sha"])
  end

  it "uses remote: for the clone remote and for update fetches" do
    repo = tmp_path("git-fixture-remote")
    build_fixture_repo(repo)
    dest = tmp_path("git-remote-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "remote" => "upstream"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    remotes = `git -C #{dest} remote`.strip
    remotes.must_equal("upstream")
    `git -C #{dest} config --get remote.upstream.url`.strip.wont_be_empty

    second = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "remote" => "upstream"})
    second["changed"].as_bool.must_equal(false)
    second["msg"]?.must_be_nil
  end

  it "clones with --single-branch when single_branch: is set" do
    repo = tmp_path("git-fixture-singlebranch")
    build_fixture_repo(repo)
    dest = tmp_path("git-singlebranch-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "feature", "single_branch" => "yes"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    branches = `git -C #{dest} branch`.lines.map(&.strip).reject(&.empty?)
    branches.must_equal(["* feature"])
    File.read(File.join(dest, "file.txt")).strip.must_equal("three")
  end

  it "clones a bare repository with bare: yes" do
    repo = tmp_path("git-fixture-bare")
    build_fixture_repo(repo)
    dest = tmp_path("git-bare-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "bare" => "yes"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.exists?(File.join(dest, "HEAD")).must_equal(true)
    Dir.exists?(File.join(dest, ".git")).must_equal(false)
  end

  it "places the git dir at separate_git_dir: and leaves a gitdir pointer" do
    repo = tmp_path("git-fixture-sepdir")
    build_fixture_repo(repo)
    dest = tmp_path("git-sepdir-dest")
    sep = tmp_path("git-sepdir-gitdir")
    `rm -rf #{dest} #{sep}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "separate_git_dir" => sep})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.file?(File.join(dest, ".git")).must_equal(true)
    File.read(File.join(dest, ".git")).strip.must_equal("gitdir: #{sep}")
    File.exists?(File.join(sep, "config")).must_equal(true)
  end

  it "applies umask: to files created by the checkout" do
    repo = tmp_path("git-fixture-umask")
    build_fixture_repo(repo)
    dest = tmp_path("git-umask-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "umask" => "077"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    perms = File.info(File.join(dest, "file.txt")).permissions.value
    (perms & 0o077).must_equal(0)
  end

  it "fails for a non-octal umask" do
    repo = tmp_path("git-fixture-umask-bad")
    build_fixture_repo(repo)

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => tmp_path("git-umask-bad-dest"), "umask" => "abc"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("umask must be an octal integer")
  end

  it "fails verify_commit: on an unsigned commit" do
    repo = tmp_path("git-fixture-verify")
    build_fixture_repo(repo)
    dest = tmp_path("git-verify-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "verify_commit" => "yes"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Failed to verify GPG signature")
  end

  it "builds fixture commits without a signature" do
    repo = tmp_path("git-fixture-nosig")
    build_fixture_repo(repo)

    head = `git -C #{repo} cat-file commit HEAD`
    head.includes?("gpgsig").must_equal(false)
  end

  it "uses executable: instead of the plain git binary" do
    repo = tmp_path("git-fixture-executable")
    build_fixture_repo(repo)
    dest = tmp_path("git-executable-dest")
    `rm -rf #{dest}`
    shim = tmp_path("git-shim")
    log = tmp_path("git-shim.log")
    File.delete(log) if File.exists?(log)
    File.write(shim, "#!/bin/sh\necho \"$@\" >> #{log}\nexec git \"$@\"\n")
    File.chmod(shim, 0o755)

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "executable" => shim})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(File.join(dest, "file.txt")).strip.must_equal("two")
    File.exists?(log).must_equal(true)
    File.read(log).must_include("clone")
  end

  it "builds GIT_SSH_COMMAND from ssh_opts:, key_file: and accept_hostkey:" do
    repo = tmp_path("git-fixture-ssh")
    build_fixture_repo(repo)
    dest = tmp_path("git-ssh-dest")
    `rm -rf #{dest}`
    shim_dir = tmp_path("ssh-shim-dir")
    Dir.mkdir_p(shim_dir)
    log = tmp_path("ssh-shim.log")
    File.delete(log) if File.exists?(log)
    write_exec_shim(File.join(shim_dir, "ssh"), log)
    env = %({"PATH": "#{shim_dir}:#{ENV["PATH"]}"})

    result = PluginSpecHelper.run("git", {
      "repo"           => "ssh://git@example.com/example/example.git",
      "dest"           => dest,
      "ssh_opts"       => "-o Port=2222",
      "key_file"       => "/tmp/id_test",
      "accept_hostkey" => "yes",
      "_environment"   => env,
    })

    result["failed"].as_bool.must_equal(true)
    logged = File.read(log)
    logged.must_include("-o Port=2222")
    logged.must_include("-o StrictHostKeyChecking=no")
    logged.must_include("-o BatchMode=yes")
    logged.must_include("-i /tmp/id_test")
    logged.must_include("-o IdentitiesOnly=yes")
  end

  it "passes BatchMode=yes to ssh even when no ssh option is given" do
    dest = tmp_path("git-ssh-default-dest")
    `rm -rf #{dest}`
    shim_dir = tmp_path("ssh-shim-default-dir")
    Dir.mkdir_p(shim_dir)
    log = tmp_path("ssh-shim-default.log")
    File.delete(log) if File.exists?(log)
    write_exec_shim(File.join(shim_dir, "ssh"), log)
    env = %({"PATH": "#{shim_dir}:#{ENV["PATH"]}"})

    result = PluginSpecHelper.run("git", {
      "repo"         => "ssh://git@example.com/example/example.git",
      "dest"         => dest,
      "_environment" => env,
    })

    result["failed"].as_bool.must_equal(true)
    File.read(log).must_include("-o BatchMode=yes")
  end

  it "builds the default GIT_SSH_COMMAND from GIT_SSH_COMMAND and GIT_SSH_OPTS" do
    dest = tmp_path("git-ssh-env-dest")
    `rm -rf #{dest}`
    shim_dir = tmp_path("ssh-shim-env-dir")
    Dir.mkdir_p(shim_dir)
    log = tmp_path("ssh-shim-env.log")
    File.delete(log) if File.exists?(log)
    write_exec_shim(File.join(shim_dir, "ssh"), log)
    env = %({"PATH": "#{shim_dir}:#{ENV["PATH"]}", "GIT_SSH_COMMAND": "ssh -o Port=2022", "GIT_SSH_OPTS": "-o User=git"})

    result = PluginSpecHelper.run("git", {
      "repo"         => "ssh://git@example.com/example/example.git",
      "dest"         => dest,
      "_environment" => env,
    })

    result["failed"].as_bool.must_equal(true)
    logged = File.read(log)
    logged.must_include("-o Port=2022")
    logged.must_include("-o User=git")
    logged.must_include("-o BatchMode=yes")
  end

  it "adds StrictHostKeyChecking=accept-new for accept_newhostkey:" do
    repo = tmp_path("git-fixture-ssh-newkey")
    build_fixture_repo(repo)
    dest = tmp_path("git-ssh-newkey-dest")
    `rm -rf #{dest}`
    shim_dir = tmp_path("ssh-shim-dir-newkey")
    Dir.mkdir_p(shim_dir)
    log = tmp_path("ssh-shim-newkey.log")
    File.delete(log) if File.exists?(log)
    write_exec_shim(File.join(shim_dir, "ssh"), log, accept_version_probe: true)
    env = %({"PATH": "#{shim_dir}:#{ENV["PATH"]}"})

    result = PluginSpecHelper.run("git", {
      "repo"              => "ssh://git@example.com/example/example.git",
      "dest"              => dest,
      "accept_newhostkey" => "yes",
      "_environment"      => env,
    })

    result["failed"].as_bool.must_equal(true)
    File.read(log).must_include("-o StrictHostKeyChecking=accept-new")
    File.read(log).wont_include("StrictHostKeyChecking=no")
  end

  it "rejects mutually exclusive separate_git_dir and bare" do
    repo = tmp_path("git-fixture-mx1")
    build_fixture_repo(repo)

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => tmp_path("git-mx1-dest"),
                                          "separate_git_dir" => tmp_path("git-mx1-gitdir"), "bare" => "yes"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: separate_git_dir|bare")
  end

  it "rejects mutually exclusive accept_hostkey and accept_newhostkey" do
    repo = tmp_path("git-fixture-mx2")
    build_fixture_repo(repo)

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => tmp_path("git-mx2-dest"),
                                          "accept_hostkey" => "yes", "accept_newhostkey" => "yes"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: accept_hostkey|accept_newhostkey")
  end

  it "requires archive when archive_prefix is given" do
    repo = tmp_path("git-fixture-reqby")
    build_fixture_repo(repo)

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => tmp_path("git-reqby-dest"),
                                          "archive_prefix" => "prefix/"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing parameter(s) required by 'archive_prefix': archive")
  end

  it "reads a natively-null archive_prefix as absent for required_by, like ansible's None" do
    # validation.py's check_required_by skips a None trigger, so a
    # whole-span null template over archive_prefix must not demand archive:
    # - the clone runs as if the option were never given.
    repo = tmp_path("git-fixture-reqby-null")
    build_fixture_repo(repo)
    dest = tmp_path("git-reqby-null-dest")

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest,
                                          "archive_prefix" => Krikri::NONE_SENTINEL})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  end

  it "creates a tar archive with archive: and is idempotent on a second run" do
    repo = tmp_path("git-fixture-archive")
    build_fixture_repo(repo)
    dest = tmp_path("git-archive-dest")
    `rm -rf #{dest}`
    tarball = tmp_path("git-archive.tar")
    File.delete(tarball) if File.exists?(tarball)

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "archive" => tarball})

    result["changed"].as_bool.must_equal(true)
    File.exists?(tarball).must_equal(true)
    `tar -tf #{tarball}`.must_include("file.txt")

    second = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "archive" => tarball})
    second["changed"].as_bool.must_equal(false)
  end

  it "adds archive_prefix: paths inside the archive" do
    repo = tmp_path("git-fixture-archiveprefix")
    build_fixture_repo(repo)
    dest = tmp_path("git-archiveprefix-dest")
    `rm -rf #{dest}`
    tarball = tmp_path("git-archiveprefix.tar")
    File.delete(tarball) if File.exists?(tarball)

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest,
                                          "archive" => tarball, "archive_prefix" => "root/"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    `tar -tf #{tarball}`.must_include("root/file.txt")
  end

  it "fails for an archive: path with an unsupported extension" do
    repo = tmp_path("git-fixture-archiveext")
    build_fixture_repo(repo)
    dest = tmp_path("git-archiveext-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest,
                                          "archive" => tmp_path("git-archive.rar")})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Unable to get file extension")
  end

  it "uses reference: as a local object store on clone (creates alternates)" do
    repo = tmp_path("git-fixture-reference")
    build_fixture_repo(repo)
    reference = tmp_path("git-reference-repo")
    `rm -rf #{reference}`
    run!("git clone -q #{repo} #{reference}")
    dest = tmp_path("git-reference-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "reference" => reference})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.exists?(File.join(dest, ".git", "objects", "info", "alternates")).must_equal(true)
    File.read(File.join(dest, "file.txt")).strip.must_equal("two")
  end

  it "fetches refspec: on a fresh shallow clone before checkout" do
    repo = tmp_path("git-fixture-refspec-clone")
    build_fixture_repo(repo)
    dest = tmp_path("git-refspec-clone-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "depth" => "1",
                                          "version" => "feature", "refspec" => "+refs/heads/feature:refs/remotes/origin/feature"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(File.join(dest, "file.txt")).strip.must_equal("three")
  end

  it "fetches refspec: on update to reach a branch a shallow clone skipped" do
    repo = tmp_path("git-fixture-refspec-update")
    build_fixture_repo(repo)
    dest = tmp_path("git-refspec-update-dest")
    `rm -rf #{dest}`
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "depth" => "1"})

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "depth" => "1",
                                          "version" => "feature", "refspec" => "+refs/heads/feature:refs/remotes/origin/feature"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(File.join(dest, "file.txt")).strip.must_equal("three")
  end

  it "fails when local modifications exist and force: is not set" do
    repo = tmp_path("git-fixture-localmods")
    build_fixture_repo(repo)
    dest = tmp_path("git-localmods-dest")
    `rm -rf #{dest}`
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})
    File.write(File.join(dest, "file.txt"), "local edit\n")

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Local modifications exist")

    forced = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "force" => "yes"})
    falsey?(forced["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(File.join(dest, "file.txt")).strip.must_equal("two")
  end

  it "initializes submodules on clone (recursive default yes)" do
    main = tmp_path("git-fixture-submodules")
    sub = tmp_path("git-fixture-submodules-sub")
    build_submodule_fixture(main, sub)
    dest = tmp_path("git-submodules-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {
      "repo"         => main,
      "dest"         => dest,
      "_environment" => FILE_PROTOCOL_ENV,
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(File.join(dest, "sub", "sub.txt")).strip.must_equal("one")
  end

  it "skips submodules on clone when recursive: is no" do
    main = tmp_path("git-fixture-submodules-no")
    sub = tmp_path("git-fixture-submodules-no-sub")
    build_submodule_fixture(main, sub)
    dest = tmp_path("git-submodules-no-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {
      "repo"         => main,
      "dest"         => dest,
      "recursive"    => "no",
      "_environment" => FILE_PROTOCOL_ENV,
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.exists?(File.join(dest, "sub", "sub.txt")).must_equal(false)
  end

  it "tracks submodule branches with track_submodules: yes" do
    main = tmp_path("git-fixture-tracksub")
    sub = tmp_path("git-fixture-tracksub-sub")
    build_submodule_fixture(main, sub)
    # Advance the submodule repo after the superproject pinned it, so only
    # --remote tracking can pick up the new tip.
    run!("cd #{sub} && echo two > sub.txt && git commit -qam 'sub commit 2'")
    dest = tmp_path("git-tracksub-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {
      "repo"             => main,
      "dest"             => dest,
      "track_submodules" => "yes",
      "_environment"     => FILE_PROTOCOL_ENV,
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(File.join(dest, "sub", "sub.txt")).strip.must_equal("two")
  end

  # --- Failure-result shape parity with ansible.builtin.git -------------
  #
  # git.py reports each failure through a DIFFERENT shape, depending on
  # whether the command ran under run_command(check_rc=True) (basic.py's
  # own failure: the rstripped stderr as msg, plus cmd/rc/stdout/stderr)
  # or through one of the module's own fail_json(msg=..., stdout=, stderr=,
  # rc=, cmd=) sites. It never appends the command output to a
  # "Failed to <action>: <output>" message. Every expectation below was
  # read off ansible-playbook 2.19.11's own git.py and confirmed against
  # a live 2.19.11 run.

  it "fails a checkout of a nonexistent ref with git.py's own message and fields" do
    repo = tmp_path("git-fixture-checkout-fail")
    build_fixture_repo(repo)
    dest = tmp_path("git-checkout-fail-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "no-such-ref"})

    result["failed"].as_bool.must_equal(true)
    # switch_version()'s fail_json: the message is the module's own
    # wording, and the pathspec error is NOT appended to it.
    result["msg"].as_s.must_equal("Failed to checkout no-such-ref")
    # ... with the command, its rc, and both streams as siblings. git.py
    # hands fail_json the argv LIST, so `cmd` is a JSON array, not a
    # joined string.
    cmd = result["cmd"].as_a.map(&.as_s)
    cmd.last(3).must_equal(["checkout", "--force", "no-such-ref"])
    cmd.first.ends_with?("git").must_equal(true)
    result["rc"].as_i64.must_equal(1)
    result["stderr"].as_s.must_include("did not match any file(s) known to git")
    result["stdout"].as_s.must_equal("")
  end

  it "reports a failed checkout's cmd as the argv array git.py passes to fail_json" do
    # Regression for #944: ansible-playbook reports
    # `"cmd": ["/usr/bin/git", "checkout", "--force", dpvald]` for a
    # switch_version() checkout failure. krikri reported the joined
    # string "/usr/bin/git checkout --force dpvald" instead, so the task
    # result's cmd key differed byte for byte.
    repo = tmp_path("git-fixture-checkout-cmd-array")
    build_fixture_repo(repo)
    dest = tmp_path("git-checkout-cmd-array-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "dpvald"})

    result["failed"].as_bool.must_equal(true)
    # Not a String: git.py builds the reported command as an argv list.
    result["cmd"].as_a.map(&.as_s).last(3).must_equal(["checkout", "--force", "dpvald"])
  end

  it "fails a clone of an existing non-empty directory with basic.py's check_rc shape" do
    repo = tmp_path("git-fixture-clone-fail")
    build_fixture_repo(repo)
    dest = tmp_path("git-clone-fail-dest")
    `rm -rf #{dest}`
    # git happily clones into an existing EMPTY directory, so the
    # "already exists" failure needs something already in there.
    FileUtils.mkdir_p(dest)
    File.write(File.join(dest, "occupied"), "")

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    # clone()'s clone command is check_rc=True, so msg is the bare
    # rstripped stderr - git.py has no "Failed to clone repository" text.
    result["msg"].as_s.must_include("already exists")
    result["msg"].as_s.wont_include("Failed to")
    result["msg"].as_s.wont_include("\n")
    result["cmd"].as_s.must_include("clone")
    result["rc"].as_i64.wont_equal(0)
    result["stderr"].as_s.must_include("already exists")
  end

  it "reports the clone command in cmd the way _clean_args renders it" do
    repo = tmp_path("git-fixture-clone-cmd")
    build_fixture_repo(repo)
    dest = tmp_path("git-clone-cmd-dest")
    `rm -rf #{dest}`
    FileUtils.mkdir_p(dest)
    File.write(File.join(dest, "occupied"), "")

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    # basic.py shlex-quotes each argv token, leaving safe ones bare -
    # krikri's own execution quoting must not leak into the reported cmd.
    result["cmd"].as_s.must_include(" --origin origin ")
    result["cmd"].as_s.wont_include("'origin'")
  end

  it "fails a post-clone refspec fetch with basic.py's check_rc shape" do
    repo = tmp_path("git-fixture-refspec-fail")
    build_fixture_repo(repo)
    dest = tmp_path("git-refspec-fail-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {
      "repo"    => repo,
      "dest"    => dest,
      "refspec" => "no-such-ref",
    })

    result["failed"].as_bool.must_equal(true)
    # clone()'s refspec fetch is also check_rc=True.
    result["msg"].as_s.must_equal("fatal: couldn't find remote ref no-such-ref")
    result["cmd"].as_s.must_include("fetch origin no-such-ref")
    result["rc"].as_i64.wont_equal(0)
  end

  # --- git_version() preflight parity ----------------------------------
  #
  # git.py resolves the binary (executable: or get_bin_path('git', True))
  # at the top of main(), then probes it with `<git> --version` before any
  # repo work. A binary that cannot be exec'd therefore fails as
  # "Error executing command." with rc = the errno - it never reaches the
  # ls-remote/clone that would otherwise produce the confusing fallout.

  it "fails an executable: that does not exist the way Popen does" do
    repo = tmp_path("git-fixture-exec-missing")
    build_fixture_repo(repo)
    missing = tmp_path("git-no-such-binary")

    result = PluginSpecHelper.run("git", {
      "repo"       => repo,
      "dest"       => tmp_path("git-exec-missing-dest"),
      "executable" => missing,
    })

    result["failed"].as_bool.must_equal(true)
    # ENOENT, and the failing command is the version probe, not an
    # ls-remote against the nonexistent binary.
    result["rc"].as_i64.must_equal(2)
    result["cmd"].as_s.must_equal("#{missing} --version")
    result["msg"].as_s.must_equal("Error executing command.")
    result["stderr"].as_s.must_equal("")
    result["stdout"].as_s.must_equal("")
  end

  it "fails a non-executable executable: with EACCES" do
    repo = tmp_path("git-fixture-exec-noexec")
    build_fixture_repo(repo)
    plain = tmp_path("git-not-executable")
    File.write(plain, "")
    File.chmod(plain, 0o644)

    result = PluginSpecHelper.run("git", {
      "repo"       => repo,
      "dest"       => tmp_path("git-exec-noexec-dest"),
      "executable" => plain,
    })

    result["failed"].as_bool.must_equal(true)
    result["rc"].as_i64.must_equal(13)
    result["cmd"].as_s.must_equal("#{plain} --version")
  end

  it "fails a bare executable: name that is not on PATH with ENOENT" do
    repo = tmp_path("git-fixture-exec-bare")
    build_fixture_repo(repo)

    result = PluginSpecHelper.run("git", {
      "repo"       => repo,
      "dest"       => tmp_path("git-exec-bare-dest"),
      "executable" => "git-not-a-real-binary-name",
    })

    result["failed"].as_bool.must_equal(true)
    result["rc"].as_i64.must_equal(2)
    result["cmd"].as_s.must_equal("git-not-a-real-binary-name --version")
  end

  it "checks the git binary before requiring dest" do
    # get_bin_path runs at the top of main(), so a PATH with no git wins
    # over the dest-required failure that follows it. An empty PATH also
    # keeps the sbin dirs get_bin_path appends out of the picture.
    repo = tmp_path("git-fixture-no-git")
    build_fixture_repo(repo)

    result = PluginSpecHelper.run("git", {"repo" => repo}, {} of String => String, "localhost",
      env: {"PATH" => "/nonexistent-git-path"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Failed to find required executable")
  end

  it "quotes the task environment's PATH when git is not on it" do
    # get_bin_path reads the MODULE process's PATH, which the task's
    # `environment:` keyword has already replaced (issue #1992), so a
    # directory the keyword prepends belongs in the failure message - the
    # plugin process's own ENV does not carry it (issue #2249,
    # lfit.python-install's `PATH: '/opt/pyenv/bin:{{ ansible_env.PATH }}'`,
    # which real ansible reports with the /opt/pyenv/bin prefix).
    repo = tmp_path("git-fixture-task-env-path")
    build_fixture_repo(repo)

    result = PluginSpecHelper.run("git", {"repo" => repo}, {} of String => String, "localhost",
      env: {"PATH" => "/opt/pyenv/bin:/nonexistent-git-path"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include(%(in paths: /opt/pyenv/bin:/nonexistent-git-path))
  end

  it "requires dest before probing a missing executable:" do
    # ...but the dest check itself runs BEFORE git_version()'s probe, so
    # with no dest at all the dest message is the one reported.
    repo = tmp_path("git-fixture-exec-vs-dest")
    build_fixture_repo(repo)

    result = PluginSpecHelper.run("git", {
      "repo"       => repo,
      "executable" => tmp_path("git-no-such-binary-2"),
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("the destination directory must be specified unless clone=no")
  end

  it "fails a non-git executable: only where clone() would" do
    # git_version() returns None for a binary that runs but is not git;
    # clone() turns that into a hard failure for single_branch: and
    # separate_git_dir: only.
    repo = tmp_path("git-fixture-not-git")
    build_fixture_repo(repo)
    not_git = tmp_path("git-true")
    File.write(not_git, "#!/bin/sh\nexit 0\n")
    File.chmod(not_git, 0o755)

    single = PluginSpecHelper.run("git", {
      "repo"          => repo,
      "dest"          => tmp_path("git-not-git-sb-dest"),
      "executable"    => not_git,
      "single_branch" => "yes",
    })
    single["failed"].as_bool.must_equal(true)
    single["msg"].as_s.must_equal("Cannot find git executable at #{not_git}")

    separate = PluginSpecHelper.run("git", {
      "repo"             => repo,
      "dest"             => tmp_path("git-not-git-sgd-dest"),
      "executable"       => not_git,
      "separate_git_dir" => tmp_path("git-not-git-sgd"),
    })
    separate["failed"].as_bool.must_equal(true)
    separate["msg"].as_s.must_equal("Cannot find git executable at #{not_git}")
  end

  it "reports a failed remote-url rewrite the way set_remote_url does" do
    # set_remote_url()'s fail_json concatenates out/err into the message
    # and passes neither rc nor cmd.
    repo = tmp_path("git-fixture-seturl-fail")
    build_fixture_repo(repo)
    dest = tmp_path("git-seturl-fail-dest")
    `rm -rf #{dest}`
    run!("git clone -q #{repo} #{dest}")
    # Break the repo so `git remote set-url` fails while the module still
    # takes the update path: a .git/config that is a DIRECTORY satisfies
    # git.py's os.path.exists(gitconfig) gate but leaves git unable to
    # read or write the config.
    run!("rm -f #{dest}/.git/config && mkdir #{dest}/.git/config")

    other = tmp_path("git-seturl-fail-other")
    build_fixture_repo(other)
    result = PluginSpecHelper.run("git", {"repo" => other, "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Failed to set a new url")
    result.as_h.has_key?("rc").must_equal(false)
    result.as_h.has_key?("cmd").must_equal(false)
    result.as_h.has_key?("stdout").must_equal(false)
    result.as_h.has_key?("stderr").must_equal(false)
  end
end

# Shapes and argument handling reviewed against 2.21.6 for issue #2595.
describe "git plugin 2595 result shapes" do
  it "treats a name: alias as repo:" do
    # git.py's argument_spec declares aliases=['name'] for repo:, and
    # _handle_aliases copies it over before the module body runs.
    repo = tmp_path("git-fixture-alias")
    build_fixture_repo(repo)
    dest = tmp_path("git-alias-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"name" => repo, "dest" => dest})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.read(File.join(dest, "file.txt")).strip.must_equal("two")
  end

  it "treats depth: 0 as no depth at all" do
    # git.py reads depth: as an int and tests `if depth:`, so 0 is falsy
    # and no --depth is passed; krikri's "--depth 0" made git fail.
    repo = tmp_path("git-fixture-depth-zero")
    build_fixture_repo(repo)
    dest = tmp_path("git-depth-zero-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "depth" => "0"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    # The full history is present, i.e. the clone was not shallow.
    `git -C #{dest} rev-list --count HEAD`.strip
      .must_equal(`git -C #{repo} rev-list --count main`.strip)
  end

  it "reports before: null on a clone: no query" do
    # main() runs result.update(before=None) before any branch, so the
    # ls-remote-only exit carries the key with a null value.
    repo = tmp_path("git-fixture-clone-no-before")
    build_fixture_repo(repo)

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => tmp_path("git-clone-no-before-dest"), "clone" => "no"})

    result["changed"].as_bool.must_equal(true)
    result.as_h.has_key?("before").must_equal(true)
    result["before"]?.must_be_nil
    result.as_h.has_key?("remote_url_changed").must_equal(false)
  end

  it "omits remote_url_changed on a clone and reports it on every update" do
    repo = tmp_path("git-fixture-remote-url-key")
    build_fixture_repo(repo)
    dest = tmp_path("git-remote-url-key-dest")
    `rm -rf #{dest}`

    clone = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})
    clone.as_h.has_key?("remote_url_changed").must_equal(false)

    update = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})
    update["remote_url_changed"].as_bool.must_equal(false)
    update.as_h.has_key?("msg").must_equal(false)
  end

  it "reports submodules_changed when it initializes submodules" do
    main = tmp_path("git-fixture-subchanged")
    sub = tmp_path("git-fixture-subchanged-sub")
    build_submodule_fixture(main, sub)
    dest = tmp_path("git-subchanged-dest")
    `rm -rf #{dest}`

    first = PluginSpecHelper.run("git", {
      "repo"         => main,
      "dest"         => dest,
      "_environment" => FILE_PROTOCOL_ENV,
    })
    first["submodules_changed"].as_bool.must_equal(true)

    second = PluginSpecHelper.run("git", {
      "repo"         => main,
      "dest"         => dest,
      "_environment" => FILE_PROTOCOL_ENV,
    })
    second.as_h.has_key?("submodules_changed").must_equal(false)
  end

  it "reports git_dir_before and git_dir_now when it relocates the git dir" do
    repo = tmp_path("git-fixture-relocate")
    build_fixture_repo(repo)
    dest = tmp_path("git-relocate-dest")
    sep = tmp_path("git-relocate-gitdir")
    `rm -rf #{dest} #{sep}`
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "separate_git_dir" => sep})

    result["changed"].as_bool.must_equal(true)
    result["git_dir_before"].as_s.must_equal("#{dest}/.git")
    result["git_dir_now"].as_s.must_equal(sep)
  end

  it "does not relocate in check mode and reports the update it would make" do
    # main() books changed=True on the relocation but its check-mode update
    # branch then recomputes it, so real answers the ordinary check-mode
    # update - krikri used to exit with a "Would relocate" result.
    repo = tmp_path("git-fixture-relocate-check")
    build_fixture_repo(repo)
    dest = tmp_path("git-relocate-check-dest")
    sep = tmp_path("git-relocate-check-gitdir")
    `rm -rf #{dest} #{sep}`
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result = PluginSpecHelper.run("git", {
      "repo"                => repo,
      "dest"                => dest,
      "separate_git_dir"    => sep,
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(false)
    result.as_h.has_key?("git_dir_before").must_equal(false)
    File.directory?(File.join(dest, ".git")).must_equal(true)
    File.exists?(sep).must_equal(false)
  end

  it "fails a broken .git pointer the way get_repo_path does" do
    repo = tmp_path("git-fixture-broken-pointer")
    build_fixture_repo(repo)
    dest = tmp_path("git-broken-pointer-dest")
    `rm -rf #{dest}`
    Dir.mkdir_p(dest)
    File.write(File.join(dest, ".git"), "gitdir: #{dest}/gone\n")

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Current repo does not have a valid reference to a separate Git dir or it refers to the invalid path")
    result["details"].as_s.must_equal("#{dest}/gone is not a directory")
    # fail_json(exception=ex): the plugin hands the cause text over under
    # `exception` (the controller projects it to the [ERROR] block's
    # "<msg>: <ex>" line and registers real's placeholder).
    result["exception"].as_s.must_equal("#{dest}/gone is not a directory")
  end

  it "reports an archive failure the way git_archive does" do
    repo = tmp_path("git-fixture-archive-fail")
    build_fixture_repo(repo)
    dest = tmp_path("git-archive-fail-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {
      "repo"    => repo,
      "dest"    => dest,
      "archive" => "#{dest}/nodir/repo.tar",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to perform archive operation")
    result["details"].as_s.must_include("Git archive command failed to create archive #{dest}/nodir/repo.tar using #{dest} directory.Error: ")
    result.as_h.has_key?("rc").must_equal(false)
  end

  it "reports the missing archive extension as a details failure" do
    repo = tmp_path("git-fixture-archive-ext")
    build_fixture_repo(repo)
    dest = tmp_path("git-archive-ext-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "archive" => "#{dest}/repo.rar"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Unable to get file extension from archive file name : #{dest}/repo.rar")
    result["details"].as_s.must_equal("Please specify archive as filename with extension. File extension can be one of ['tar', 'tar.gz', 'zip', 'tgz']")
    result.as_h.has_key?("exception").must_equal(true)
  end

  it "carries the verify command's output on a verify_commit: failure" do
    # verify_commit_sign()'s fail_json passes stdout/stderr/rc alongside the
    # msg, so the registered result keeps them.
    repo = tmp_path("git-fixture-verify-fields")
    build_fixture_repo(repo)
    dest = tmp_path("git-verify-fields-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "verify_commit" => "yes"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(%(Failed to verify GPG signature of commit/tag "HEAD"))
    result.as_h.has_key?("rc").must_equal(true)
    result.as_h.has_key?("stdout").must_equal(true)
    result.as_h.has_key?("stderr").must_equal(true)
    result.as_h.has_key?("stdout_lines").must_equal(true)
    result.as_h.has_key?("stderr_lines").must_equal(true)
  end

  it "fails a HEAD checkout whose reset ref is missing with the reset wording" do
    # Only the checkout's own fail_json carries the " HEAD" suffix; the
    # reset runs through switch_version()'s shared tail and says
    # "Failed to checkout branch <branch>", and the reset argv has no
    # trailing "--" (which would make git report a pathspec problem).
    repo = tmp_path("git-fixture-reset-fail")
    build_fixture_repo(repo)
    dest = tmp_path("git-reset-fail-dest")
    empty = tmp_path("git-reset-fail-empty")
    `rm -rf #{dest} #{empty}`
    run!("git clone -q #{repo} #{dest}")
    run!("git -C #{dest} update-ref -d refs/remotes/origin/main")
    run!("git init -q -b main #{empty} && git clone -q --bare #{empty} #{empty}.git")

    result = PluginSpecHelper.run("git", {"repo" => "#{empty}.git", "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to checkout branch main")
    result["cmd"].as_a.map(&.as_s).last(3).must_equal(["reset", "--hard", "origin/main"])
    result["stderr"].as_s.must_include("ambiguous argument 'origin/main'")
  end

  it "uses git's own rev-parse output as before/after on an empty repository" do
    # get_version() ignores the exit code, so an empty repository answers
    # the literal "HEAD" git prints before failing.
    repo = tmp_path("git-fixture-empty-before")
    build_fixture_repo(repo)
    dest = tmp_path("git-empty-before-dest")
    `rm -rf #{dest}`
    run!("git init -q -b main #{dest}")

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "update" => "no"})

    result["before"].as_s.must_equal("HEAD")
    result["after"].as_s.must_equal("HEAD")
    result["changed"].as_bool.must_equal(false)
  end

  it "reports the clone command with Python's shlex.quote" do
    # basic.py's _clean_args renders each argv element through shlex.quote,
    # whose embedded-quote spelling is '"'"' - not the shell's '\''.
    base = tmp_path("git-fixture-quote-name")
    build_fixture_repo(base)
    repo = "#{base}-we ird'name"
    File.rename(base, repo)
    dest = tmp_path("git-quote-dest")
    `rm -rf #{dest}`
    Dir.mkdir_p(dest)
    File.write(File.join(dest, "keep"), "")

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    result["cmd"].as_s.must_include(%(we ird'"'"'name))
  end

  it "reports a bare executable: value verbatim in cmd" do
    repo = tmp_path("git-fixture-bare-exec-cmd")
    build_fixture_repo(repo)
    dest = tmp_path("git-bare-exec-cmd-dest")
    `rm -rf #{dest}`
    Dir.mkdir_p(dest)
    File.write(File.join(dest, "keep"), "")

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "executable" => "git"})

    result["failed"].as_bool.must_equal(true)
    result["cmd"].as_s.starts_with?("git clone ").must_equal(true)
  end

  it "runs the clone from dest's parent directory, like clone()" do
    # run_command(cwd=dest_dirname): a relative repo: path resolves there,
    # not against the module's own cwd (where the branch/tag probes ran).
    repo = tmp_path("git-fixture-relative-repo")
    build_fixture_repo(repo)
    dest = tmp_path("git-relative-repo-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => "fixture/does-not-exist.git", "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("fixture/does-not-exist.git")
  end

  it "warns when the ssh client cannot do accept-new (and skips the option)" do
    # ssh_supports_acceptnewhostkey() runs `ssh -o StrictHostKeyChecking=
    # accept-new -V`; a client that rejects it only collects a warning, and
    # the option is left out.
    repo = tmp_path("git-fixture-acceptnew-old")
    build_fixture_repo(repo)
    dest = tmp_path("git-acceptnew-old-dest")
    fake_bin = tmp_path("git-acceptnew-old-bin")
    `rm -rf #{dest} #{fake_bin}`
    Dir.mkdir_p(fake_bin)
    File.write(File.join(fake_bin, "ssh"), "#!/bin/sh\nexit 1\n")
    File.chmod(File.join(fake_bin, "ssh"), 0o755)

    result = PluginSpecHelper.run("git", {
      "repo"              => repo,
      "dest"              => dest,
      "accept_newhostkey" => "yes",
    }, {} of String => String, "localhost", env: {"PATH" => "#{fake_bin}:/usr/local/bin:/usr/bin:/bin"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["warnings"].as_a.map(&.as_s).must_equal([
      "Your ssh client does not support accept_newhostkey option, therefore it cannot be used.",
    ])
  end

  it "fails accept_newhostkey when no ssh is on the module's PATH" do
    # ssh_supports_acceptnewhostkey()'s get_bin_path('ssh') ValueError.
    repo = tmp_path("git-fixture-acceptnew-nossh")
    build_fixture_repo(repo)
    dest = tmp_path("git-acceptnew-nossh-dest")
    bin_dir = tmp_path("git-acceptnew-nossh-bin")
    `rm -rf #{dest} #{bin_dir}`
    Dir.mkdir_p(bin_dir)
    File.symlink("/usr/bin/git", File.join(bin_dir, "git"))

    result = PluginSpecHelper.run("git", {
      "repo"              => repo,
      "dest"              => dest,
      "accept_newhostkey" => "yes",
    }, {} of String => String, "localhost", env: {"PATH" => bin_dir})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Remote host is missing ssh command, so you cannot use acceptnewhostkey option.")
    result["details"].as_s.must_include(%(Failed to find required executable "ssh" in paths: #{bin_dir}))
  end

  it "expands environment variables in path options like AnsibleModule" do
    # type=path is os.path.expanduser(os.path.expandvars(value)); krikri
    # only expanded ~, so `dest: $HOME/x` cloned into a literal `$HOME`
    # directory of the module's own cwd.
    repo = tmp_path("git-fixture-pathvar")
    build_fixture_repo(repo)
    home = tmp_path("git-pathvar-home")
    `rm -rf #{home}`
    Dir.mkdir_p(home)

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => "$HOME/fromenv"},
      {} of String => String, "localhost", env: {"HOME" => home})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.directory?(File.join(home, "fromenv", ".git")).must_equal(true)
  end

  it "checks the git binary before reporting a bad umask" do
    # git.py resolves git_path before its umask check, so a task with both
    # problems reports the missing binary.
    repo = tmp_path("git-fixture-umask-order")
    build_fixture_repo(repo)
    dest = tmp_path("git-umask-order-dest")
    `rm -rf #{dest}`

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "umask" => "zz"},
      {} of String => String, "localhost", env: {"PATH" => "/nonexistent-git-path"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Failed to find required executable")
  end
end

private def env_json_with_path(extra_path : String?, extra : Hash(String, String) = {} of String => String) : String
  env = {} of String => String
  extra.each { |k, v| env[k] = v }
  env["PATH"] = extra_path ? "#{extra_path}:#{ENV["PATH"]?}" : (ENV["PATH"]? || "/usr/bin:/bin")
  env.to_json
end

private def write_ssh_probe_shim(dir : String, log : String, accept_new_probe : Bool = true) : Nil
  Dir.mkdir_p(dir)
  shim = File.join(dir, "ssh")
  probe = accept_new_probe ? %(if [ "$3" = "-V" ]; then exit 0; fi\n) : %(if [ "$3" = "-V" ]; then exit 1; fi\n)
  File.write(shim, "#!/bin/sh\n#{probe}printf '%s' \"$GIT_SSH_COMMAND\" > \"#{log}\"\nexit 1\n")
  File.chmod(shim, 0o755)
end

describe "git plugin full byte parity" do
  it "sanitizes ssh URLs in check_rc failure cmd and msg but not stderr" do
    repo = tmp_path("parity-heuristic-repo")
    build_fixture_repo(repo)
    dest = tmp_path("parity-heuristic-dest")
    shim_dir = tmp_path("parity-heuristic-bin")
    Dir.mkdir_p(shim_dir)
    File.write(File.join(shim_dir, "ssh"), "#!/bin/sh\necho 'connect ssh://git@example.invalid/x.git failed' >&2\nexit 1\n")
    File.chmod(File.join(shim_dir, "ssh"), 0o755)

    result = PluginSpecHelper.run("git", {
      "repo"         => "ssh://git@example.invalid/x.git",
      "dest"         => dest,
      "_environment" => env_json_with_path(shim_dir),
    })

    result["failed"].as_bool.must_equal(true)
    result["cmd"].as_s.includes?("ls-remote 'ssh:********@example.invalid/x.git'").must_equal(true)
    result["msg"].as_s.includes?("ssh:********@example.invalid/x.git").must_equal(true)
    result["msg"].as_s.includes?("ssh://git@").must_equal(false)
    result["stderr"].as_s.includes?("ssh://git@example.invalid/x.git").must_equal(true)
    result.as_h.keys.must_equal(["msg", "rc", "cmd", "stdout", "stderr", "stdout_lines", "stderr_lines", "changed", "exception", "failed"])
  end

  it "orders switch_version checkout failure output like UnifiedTaskResult" do
    repo = tmp_path("parity-order-repo")
    build_fixture_repo(repo)
    dest = tmp_path("parity-order-dest")
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "no-such-ref"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to checkout no-such-ref")
    result.as_h.keys.must_equal(["msg", "rc", "stdout", "stderr", "cmd", "stdout_lines", "stderr_lines", "changed", "exception", "failed"])
    result["cmd"].as_a.map(&.as_s).last(3).must_equal(["checkout", "--force", "no-such-ref"])
  end

  it "accepts Python int base-8 umask forms and treats a null umask as unset" do
    repo = tmp_path("parity-umask-repo")
    build_fixture_repo(repo)

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => tmp_path("parity-umask-0o77"), "umask" => "0o77"})
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    (File.info(File.join(tmp_path("parity-umask-0o77"), "file.txt")).permissions.value & 0o077).must_equal(0)

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => tmp_path("parity-umask-under"), "umask" => "0o_7_7"})
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => tmp_path("parity-umask-1_0"), "umask" => "1_0"})
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)

    bad = PluginSpecHelper.run("git", {"repo" => repo, "dest" => tmp_path("parity-umask-888"), "umask" => "888"})
    bad["failed"].as_bool.must_equal(true)
    bad["msg"].as_s.must_equal("umask must be an octal integer")
    bad["details"].as_s.must_equal("invalid literal for int() with base 8: '888'")

    null = PluginSpecHelper.run_raw("git", {
      "repo"  => JSON::Any.new(repo),
      "dest"  => JSON::Any.new(tmp_path("parity-umask-null")),
      "umask" => JSON::Any.new(nil),
    })
    falsey?(null["failed"]?.try(&.as_bool)).must_equal(true)
    null["changed"].as_bool.must_equal(true)
  end

  it "masks high and negative umask values to the low permission bits" do
    repo = tmp_path("parity-umask-mask-repo")
    build_fixture_repo(repo)

    high = PluginSpecHelper.run("git", {"repo" => repo, "dest" => tmp_path("parity-umask-high"), "umask" => "0o1000"})
    falsey?(high["failed"]?.try(&.as_bool)).must_equal(true)
    high["changed"].as_bool.must_equal(true)

    unless PluginSpecHelper.running_as_root?
      neg = PluginSpecHelper.run("git", {"repo" => repo, "dest" => tmp_path("parity-umask-neg"), "umask" => "-1"})
      neg["failed"].as_bool.must_equal(true)
      neg["msg"].as_s.must_include("Permission denied")
    end
  end

  it "lets archive override changed and keeps relocation keys on update=no" do
    repo = tmp_path("parity-archive-override-repo")
    build_fixture_repo(repo)
    tarball = tmp_path("parity-archive-override.tar")
    first_dest = tmp_path("parity-archive-override-first")
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => first_dest, "archive" => tarball})

    same_clone = tmp_path("parity-archive-override-second")
    cloned = PluginSpecHelper.run("git", {"repo" => repo, "dest" => same_clone, "archive" => tarball})
    cloned["changed"].as_bool.must_equal(false)

    dest = tmp_path("parity-archive-relocate-dest")
    sep = tmp_path("parity-archive-relocate-gitdir")
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})
    relocated = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => dest, "archive" => tarball,
      "separate_git_dir" => sep, "update" => "no",
    })
    relocated["changed"].as_bool.must_equal(false)
    relocated["git_dir_before"].as_s.must_equal("#{dest}/.git")
    relocated["git_dir_now"].as_s.must_equal(sep)
  end

  it "runs verify_commit inside clone for bare repos and non-default branches" do
    repo = tmp_path("parity-verify-clone-repo")
    build_fixture_repo(repo)

    bare = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => tmp_path("parity-verify-bare-dest"),
      "bare" => "yes", "verify_commit" => "yes",
    })
    bare["failed"].as_bool.must_equal(true)
    bare["msg"].as_s.must_equal(%(Failed to verify GPG signature of commit/tag "HEAD"))

    feature = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => tmp_path("parity-verify-feature-dest"),
      "version" => "feature", "verify_commit" => "yes",
    })
    feature["failed"].as_bool.must_equal(true)
    feature["msg"].as_s.must_equal(%(Failed to verify GPG signature of commit/tag "feature"))
    feature["stderr"].as_s.must_include("commit 'feature' not found")
  end

  it "resolves separate_git_dir through realpath when relocating" do
    repo = tmp_path("parity-sep-realpath-repo")
    build_fixture_repo(repo)
    real_dir = tmp_path("parity-sep-real")
    Dir.mkdir_p(real_dir)
    link_dir = tmp_path("parity-sep-link")
    File.symlink(real_dir, link_dir)
    dest = tmp_path("parity-sep-realpath-dest")
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => dest, "separate_git_dir" => "#{link_dir}/gitdir",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    expected = "#{real_dir}/gitdir"
    result["git_dir_now"].as_s.must_equal(expected)
    File.read(File.join(dest, ".git")).must_equal("gitdir: #{expected}")
  end

  it "compares remote URLs with unfrackgitpath normalization" do
    repo = tmp_path("parity-url-repo")
    build_fixture_repo(repo)
    dest = tmp_path("parity-url-dest")
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})
    run!("git -C #{dest} remote set-url origin 'file://#{repo}/./'")

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result["changed"].as_bool.must_equal(false)
    result["remote_url_changed"].as_bool.must_equal(false)
    `git -C #{dest} config --get remote.origin.url`.strip.must_equal("file://#{repo}/./")
  end

  it "treats empty-string optional parameters as absent" do
    repo = tmp_path("parity-empty-repo")
    build_fixture_repo(repo)

    result = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => tmp_path("parity-empty-dest"),
      "key_file" => "", "reference" => "", "refspec" => "", "separate_git_dir" => "",
      "archive" => "", "executable" => "",
    })
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    Dir.exists?(File.join(tmp_path("parity-empty-dest"), ".git")).must_equal(true)
    File.file?(File.join(tmp_path("parity-empty-dest"), ".git")).must_equal(false)
  end

  it "turns explicit null version and remote into empty strings" do
    repo = tmp_path("parity-null-repo")
    build_fixture_repo(repo)

    version = PluginSpecHelper.run_raw("git", {
      "repo"    => JSON::Any.new(repo),
      "dest"    => JSON::Any.new(tmp_path("parity-null-version")),
      "version" => JSON::Any.new(nil),
    })
    version["failed"].as_bool.must_equal(true)
    version["msg"].as_s.must_equal("Failed to checkout ")

    remote = PluginSpecHelper.run_raw("git", {
      "repo"   => JSON::Any.new(repo),
      "dest"   => JSON::Any.new(tmp_path("parity-null-remote")),
      "remote" => JSON::Any.new(nil),
    })
    remote["failed"].as_bool.must_equal(true)
    remote["msg"].as_s.must_include("not a valid remote name")
    remote["cmd"].as_s.must_include("--origin ''")
  end

  it "builds exact GIT_SSH_COMMAND strings like set_git_ssh_env" do
    cases = [
      {params: {} of String => String, expected: "ssh  -o BatchMode=yes"},
      {params: {"ssh_opts" => "-o Port=2222"}, expected: "ssh  -o Port=2222 -o BatchMode=yes"},
      {params: {"accept_hostkey" => "yes"}, expected: "ssh  -o StrictHostKeyChecking=no -o BatchMode=yes"},
      {
        params:   {"accept_hostkey" => "yes", "ssh_opts" => "-o StrictHostKeyChecking=accept-new"},
        expected: "ssh  -o StrictHostKeyChecking=accept-new -o StrictHostKeyChecking=no -o BatchMode=yes",
      },
      {params: {"key_file" => "/tmp/id_test"}, expected: "ssh  -o BatchMode=yes  -i /tmp/id_test -o IdentitiesOnly=yes"},
      {
        params:   {"key_file" => "/tmp/id_test", "ssh_opts" => "-i /tmp/id_test"},
        expected: "ssh  -i /tmp/id_test -o BatchMode=yes -o IdentitiesOnly=yes",
      },
      {params: {"accept_newhostkey" => "yes"}, expected: "ssh  -o StrictHostKeyChecking=accept-new -o BatchMode=yes"},
    ]

    cases.each_with_index do |entry, index|
      shim_dir = tmp_path("parity-ssh-bin-#{index}")
      log = tmp_path("parity-ssh-cmd-#{index}")
      write_ssh_probe_shim(shim_dir, log)
      params = entry[:params].merge({
        "repo"         => "ssh://git@example.invalid/x.git",
        "dest"         => tmp_path("parity-ssh-dest-#{index}"),
        "_environment" => env_json_with_path(shim_dir),
      })
      result = PluginSpecHelper.run("git", params)
      result["failed"].as_bool.must_equal(true)
      File.read(log).must_equal(entry[:expected])
    end

    shim_dir = tmp_path("parity-ssh-bin-env")
    log = tmp_path("parity-ssh-cmd-env")
    write_ssh_probe_shim(shim_dir, log)
    result = PluginSpecHelper.run("git", {
      "repo"         => "ssh://git@example.invalid/x.git",
      "dest"         => tmp_path("parity-ssh-dest-env"),
      "ssh_opts"     => "-o User=git",
      "_environment" => env_json_with_path(shim_dir, {
        "GIT_SSH_COMMAND" => "ssh -o Port=2022",
        "GIT_SSH_OPTS"    => "-o User2=git",
      }),
    })
    result["failed"].as_bool.must_equal(true)
    File.read(log).must_equal("ssh -o Port=2022 -o User2=git -o User=git -o BatchMode=yes")

    shim_dir = tmp_path("parity-ssh-bin-old")
    log = tmp_path("parity-ssh-cmd-old")
    write_ssh_probe_shim(shim_dir, log, accept_new_probe: false)
    result = PluginSpecHelper.run("git", {
      "repo"              => "ssh://git@example.invalid/x.git",
      "dest"              => tmp_path("parity-ssh-dest-old"),
      "accept_newhostkey" => "yes",
      "_environment"      => env_json_with_path(shim_dir),
    })
    result["failed"].as_bool.must_equal(true)
    File.read(log).must_equal("ssh  -o BatchMode=yes")
    result["warnings"].as_a.map(&.as_s).must_equal([
      "Your ssh client does not support accept_newhostkey option, therefore it cannot be used.",
    ])
  end

  it "matches old git version warnings and behavior" do
    repo = tmp_path("parity-oldgit-repo")
    build_fixture_repo(repo)
    shim = tmp_path("parity-oldgit-shim")
    File.write(shim, "#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo 'git version 1.8.0'; exit 0; fi\nexec git \"$@\"\n")
    File.chmod(shim, 0o755)

    dest = tmp_path("parity-oldgit-depth-dest")
    depth = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => dest, "depth" => "1", "executable" => shim,
    })
    falsey?(depth["failed"]?.try(&.as_bool)).must_equal(true)
    depth["warnings"].as_a.map(&.as_s).must_equal([
      "git version is too old to fully support the depth argument. Falling back to full checkouts.",
    ])
    `git -C #{dest} rev-list --count HEAD`.strip.must_equal(`git -C #{repo} rev-list --count main`.strip)

    old_single_shim = tmp_path("parity-oldgit-single-shim")
    File.write(old_single_shim, "#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo 'git version 1.7.0'; exit 0; fi\nexec git \"$@\"\n")
    File.chmod(old_single_shim, 0o755)
    single_dest = tmp_path("parity-oldgit-single-dest")
    single = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => single_dest, "version" => "feature",
      "single_branch" => "yes", "executable" => old_single_shim,
    })
    falsey?(single["failed"]?.try(&.as_bool)).must_equal(true)
    single["warnings"].as_a.map(&.as_s).must_equal([
      "git version '1.7.0' is too old to use 'single-branch'. Ignoring.",
    ])
    branches = `git -C #{single_dest} branch --no-color`.lines.map(&.strip)
    branches.includes?("main").must_equal(true)
    branches.includes?("* feature").must_equal(true)
  end

  it "does not fail single_branch on the update path for a non-git executable" do
    repo = tmp_path("parity-notgit-repo")
    build_fixture_repo(repo)
    shim = tmp_path("parity-notgit-shim")
    File.write(shim, "#!/bin/sh\nexit 0\n")
    File.chmod(shim, 0o755)
    dest = tmp_path("parity-notgit-dest")
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => dest, "executable" => shim, "single_branch" => "yes",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    result["remote_url_changed"].as_bool.must_equal(true)
    result["before"].as_s.must_equal("")
    result["after"].as_s.must_equal("")
  end

  it "rejects a HEAD branch spelling that starts with a dash" do
    repo = tmp_path("parity-dashhead-repo")
    build_fixture_repo(repo)
    dest = tmp_path("parity-dashhead-dest")
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})
    File.write(File.join(dest, ".git", "HEAD"), "ref: refs/heads/-x\n")

    result = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => dest,
      "force" => "yes", "_ansible_check_mode" => "true",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Invalid branch name (-x) from #{dest}/.git/HEAD in origin")
  end

  it "keeps a branch whose name merely contains detached as a normal HEAD branch" do
    repo = tmp_path("parity-detachedname-repo")
    build_fixture_repo(repo)
    run!("cd #{repo} && git checkout -q -b my-detached-feature main && echo d > det.txt && git add det.txt && git commit -q -m det && git checkout -q main")
    target = `git -C #{repo} rev-parse my-detached-feature`.strip
    dest = tmp_path("parity-detachedname-dest")
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "version" => "my-detached-feature"})

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result["changed"].as_bool.must_equal(false)
    result["after"].as_s.must_equal(target)
  end

  it "reports get_branches failure with ansible's data-failure shape" do
    repo = tmp_path("parity-branchfail-repo")
    build_fixture_repo(repo)
    shim = tmp_path("parity-branchfail-shim")
    File.write(shim, "#!/bin/sh\nif [ \"$1\" = \"branch\" ]; then echo BRANCHERR >&2; exit 1; fi\nexec git \"$@\"\n")
    File.chmod(shim, 0o755)
    dest = tmp_path("parity-branchfail-dest")
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => dest, "executable" => shim, "version" => "HEAD",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Could not determine branch data - received ")
    result["stdout"].as_s.must_equal("")
    result["stderr"].as_s.must_equal("BRANCHERR\n")
    result.as_h.keys.must_equal(["msg", "stdout", "stderr", "stdout_lines", "stderr_lines", "changed", "exception", "failed"])
  end

  it "reports get_annotated_tags failure with ansible's data-failure shape" do
    repo = tmp_path("parity-tagfail-repo")
    build_fixture_repo(repo)
    shim = tmp_path("parity-tagfail-shim")
    File.write(shim, "#!/bin/sh\nif [ \"$1\" = \"for-each-ref\" ]; then echo TAGERR >&2; exit 3; fi\nexec git \"$@\"\n")
    File.chmod(shim, 0o755)

    result = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => tmp_path("parity-tagfail-dest"),
      "executable" => shim, "verify_commit" => "yes",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Could not determine tag data - received ")
    result["stdout"].as_s.must_equal("")
    result["stderr"].as_s.must_equal("TAGERR\n")
    result.as_h.keys.must_equal(["msg", "stdout", "stderr", "stdout_lines", "stderr_lines", "changed", "exception", "failed"])
  end

  it "passes executable arguments without an injected -C and its cwd instead" do
    repo = tmp_path("parity-argvcwd-repo")
    build_fixture_repo(repo)
    shim = tmp_path("parity-argvcwd-shim")
    log = tmp_path("parity-argvcwd-log")
    File.write(shim, "#!/bin/sh\necho \"$@\" >> \"#{log}\"\nexec git \"$@\"\n")
    File.chmod(shim, 0o755)
    dest = tmp_path("parity-argvcwd-dest")

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "executable" => shim})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(log).includes?("-C ").must_equal(false)
    File.read(log).must_include("clone --origin origin file://#{repo} #{dest}")
  end

  it "rewrites the remote URL during a check-mode --diff fetch like real fetch()" do
    origin = tmp_path("parity-diff-origin")
    other = tmp_path("parity-diff-other")
    build_fixture_repo(origin)
    run!("git clone -q #{origin} #{other}")
    run!("git -C #{other} config user.email test@example.com && git -C #{other} config user.name Test && git -C #{other} config commit.gpgsign false && cd #{other} && echo advanced > adv.txt && git add adv.txt && env GIT_AUTHOR_DATE='2020-01-01T00:00:00Z' GIT_COMMITTER_DATE='2020-01-01T00:00:00Z' git commit -q -m advanced")
    dest = tmp_path("parity-diff-dest")
    run!("git clone -q #{other} #{dest} && git -C #{dest} checkout -q v1")

    result = PluginSpecHelper.run("git", {
      "repo"                => origin,
      "dest"                => dest,
      "_ansible_check_mode" => "true",
      "_ansible_diff"       => "true",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    result["remote_url_changed"].as_bool.must_equal(true)
    result["diff"].as_h["prepared"].as_s.must_include("+advanced")
    `git -C #{dest} config --get remote.origin.url`.strip.must_equal("file://#{origin}")
  end

  it "moves a fresh archive into an existing archive directory" do
    repo = tmp_path("parity-archivedir-repo")
    build_fixture_repo(repo)
    archive = tmp_path("parity-archivedir.tar")
    Dir.mkdir_p(archive)
    dest = tmp_path("parity-archivedir-dest")

    result = PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest, "archive" => archive})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    Dir.children(archive).size.must_equal(1)
  end

  it "emits the changed-string conversion warning for an empty remote URL in check mode" do
    repo = tmp_path("parity-emptyurl-repo")
    build_fixture_repo(repo)
    dest = tmp_path("parity-emptyurl-dest")
    run!("git clone -q #{repo} #{dest}")
    shim = tmp_path("parity-emptyurl-shim")
    File.write(shim, "#!/bin/sh\nif [ \"$1\" = \"ls-remote\" ] && [ \"$2\" = \"--get-url\" ]; then exit 0; fi\nexec git \"$@\"\n")
    File.chmod(shim, 0o755)

    result = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => dest, "executable" => shim,
      "_ansible_check_mode" => "true",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["remote_url_changed"].raw.must_equal("")
    result["warnings"].as_a.map(&.as_s).must_equal([
      "Value for result key 'changed' of type str was converted to bool.",
    ])
    result["_ansible_conversion_obj"].as_h.has_key?("Value for result key 'changed' of type str was converted to bool.").must_equal(true)
  end

  it "orders the interpreter discovery warning before a module warning" do
    repo = tmp_path("parity-warnorder-repo")
    shas = build_fixture_repo(repo)
    dest = tmp_path("parity-warnorder-dest")
    playbook = tmp_path("parity-warnorder-pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        tasks:
          - name: clone
            ansible.builtin.git:
              repo: #{repo}
              dest: #{dest}
              version: #{shas["first_sha"]}
              depth: 1
            register: r
          - debug:
              msg: "{{ r.warnings | to_json }}"
      YAML
    binary = File.expand_path("../../bin/krikri-playbook", __DIR__)
    out_io = IO::Memory.new
    err_io = IO::Memory.new
    status = Process.run(binary, ["-i", "localhost,", "-c", "local", playbook], output: out_io, error: err_io)
    status.success?.must_equal(true, err_io.to_s)
    out = out_io.to_s
    host_idx = out.index("Host 'localhost' is using the discovered Python interpreter")
    depth_idx = out.index("Ignoring depth argument.")
    host_idx.wont_be_nil
    depth_idx.wont_be_nil
    (host_idx.not_nil! < depth_idx.not_nil!).must_equal(true)
  end

  it "creates missing relocation parents like shutil.move" do
    repo = tmp_path("parity-relparent-repo")
    build_fixture_repo(repo)
    dest = tmp_path("parity-relparent-dest")
    sep = tmp_path("parity-relparent-missing/nested/gitdir")
    PluginSpecHelper.run("git", {"repo" => repo, "dest" => dest})

    result = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => dest, "separate_git_dir" => sep,
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    result["git_dir_now"].as_s.must_equal(sep)
    Dir.exists?(sep).must_equal(true)
    File.read(File.join(dest, ".git")).must_equal("gitdir: #{sep}")
  end

  # --- gpg_allowlist with real signatures -------------------------------
  #
  # Every expectation below was read off ansible-core 2.21.6's own git.py
  # (verify_commit_sign/get_gpg_fingerprint) and confirmed against a live
  # 2.21.6 run on the same fixtures.

  it "verifies an allowlisted gpg-signed commit" do
    skip "gpg is not available here" unless gpg_available?
    home = gpg_fixture_home("git-gpg-home-ok")
    fingerprint = gpg_generate_key(home, "Krikri Test <test@example.com>")
    skip "gpg cannot generate a key here" unless fingerprint
    fpr = fingerprint.not_nil!
    repo = tmp_path("git-gpg-ok-repo")
    build_signed_fixture_repo(repo, home, fpr)
    signed = `git -C #{repo} rev-parse signed-tag^{commit}`.strip
    dest = tmp_path("git-gpg-ok-dest")

    result = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => dest, "version" => signed,
      "verify_commit" => "yes", "gpg_allowlist" => [fpr].to_json,
    }, env: {"GNUPGHOME" => home})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
  end

  it "rejects a signer outside gpg_allowlist with ansible's message and fields" do
    skip "gpg is not available here" unless gpg_available?
    home = gpg_fixture_home("git-gpg-home-reject")
    signer = gpg_generate_key(home, "Krikri Test <test@example.com>")
    skip "gpg cannot generate a key here" unless signer
    other = gpg_generate_key(home, "Other Signer <other@example.com>")
    skip "gpg cannot generate a second key here" unless other
    repo = tmp_path("git-gpg-reject-repo")
    build_signed_fixture_repo(repo, home, signer.not_nil!)
    signed = `git -C #{repo} rev-parse signed-tag^{commit}`.strip
    dest = tmp_path("git-gpg-reject-dest")

    result = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => dest, "version" => signed,
      "verify_commit" => "yes", "gpg_allowlist" => [other.not_nil!].to_json,
    }, env: {"GNUPGHOME" => home})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "The gpg_allowlist does not include the public key \"#{signer}\" for this commit")
    result["rc"].as_i.must_equal(0)
    result["stderr"].as_s.must_include("VALIDSIG #{signer}")
    result.as_h.keys.must_equal(["msg", "rc", "stdout", "stderr", "stdout_lines",
                                 "stderr_lines", "changed", "exception", "failed"])
  end

  it "verifies an allowlisted signed annotated tag through verify-tag" do
    skip "gpg is not available here" unless gpg_available?
    home = gpg_fixture_home("git-gpg-home-tag")
    fingerprint = gpg_generate_key(home, "Krikri Test <test@example.com>")
    skip "gpg cannot generate a key here" unless fingerprint
    fpr = fingerprint.not_nil!
    repo = tmp_path("git-gpg-tag-repo")
    build_signed_fixture_repo(repo, home, fpr)
    dest = tmp_path("git-gpg-tag-dest")

    result = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => dest, "version" => "signed-tag",
      "verify_commit" => "yes", "gpg_allowlist" => [fpr].to_json,
    }, env: {"GNUPGHOME" => home})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
  end

  it "fails gpg_allowlist on an unsigned commit with verify_commit's message" do
    skip "gpg is not available here" unless gpg_available?
    home = gpg_fixture_home("git-gpg-home-unsigned")
    fingerprint = gpg_generate_key(home, "Krikri Test <test@example.com>")
    skip "gpg cannot generate a key here" unless fingerprint
    repo = tmp_path("git-gpg-unsigned-repo")
    build_signed_fixture_repo(repo, home, fingerprint.not_nil!)
    unsigned = `git -C #{repo} rev-parse HEAD`.strip
    dest = tmp_path("git-gpg-unsigned-dest")

    result = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => dest, "version" => unsigned,
      "verify_commit" => "yes", "gpg_allowlist" => [fingerprint.not_nil!].to_json,
    }, env: {"GNUPGHOME" => home})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to verify GPG signature of commit/tag \"#{unsigned}\"")
    result["rc"].as_i.must_equal(1)
    result["stderr"].as_s.must_equal("")
  end

  it "reports a missing fingerprint as None like git.py's %s formatting" do
    repo = tmp_path("git-gpg-none-repo")
    build_fixture_repo(repo)
    shim = tmp_path("git-gpg-none-shim")
    File.write(shim, "#!/bin/sh\n" \
                     "if [ \"$1\" = \"verify-commit\" ] || [ \"$1\" = \"verify-tag\" ]; then exit 0; fi\n" \
                     "exec git \"$@\"\n")
    File.chmod(shim, 0o755)
    dest = tmp_path("git-gpg-none-dest")

    result = PluginSpecHelper.run("git", {
      "repo" => repo, "dest" => dest, "executable" => shim, "version" => "HEAD",
      "verify_commit" => "yes", "gpg_allowlist" => ["some-fingerprint"].to_json,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "The gpg_allowlist does not include the public key \"None\" for this commit")
    result["rc"].as_i.must_equal(0)
    result["stderr"].as_s.must_equal("")
  end

  it "treats an unmerged submodule index as local modifications" do
    main = tmp_path("git-unmerged-sub")
    sub = tmp_path("git-unmerged-sub-repo")
    build_submodule_fixture(main, sub)
    dest = tmp_path("git-unmerged-dest")
    run!("git clone -q #{main} #{dest} && cd #{dest} && " \
         "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always " \
         "git submodule update -q --init")
    pinned = `git -C #{dest} rev-parse HEAD:sub`.strip
    entries = tmp_path("git-unmerged-index")
    File.write(entries, "160000 #{pinned} 1\tsub\n160000 #{pinned} 2\tsub\n160000 #{pinned} 3\tsub\n")
    run!("cd #{dest} && git update-index --index-info < #{entries}")
    head = `git -C #{dest} rev-parse HEAD`.strip

    result = PluginSpecHelper.run("git", {"repo" => main, "dest" => dest, "version" => "HEAD"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Local modifications exist in the destination: #{dest} (force=no).")
    result["before"].as_s.must_equal(head)

    forced = PluginSpecHelper.run("git", {
      "repo" => main, "dest" => dest, "version" => "HEAD", "force" => "yes",
      "_environment" => FILE_PROTOCOL_ENV,
    })

    falsey?(forced["failed"]?.try(&.as_bool)).must_equal(true)
    forced["changed"].as_bool.must_equal(true)
    forced["msg"].as_s.must_equal("Local modifications exist in the destination: #{dest}")
    forced["before"].as_s.must_equal(forced["after"].as_s)
    `git -C #{dest} submodule status`.starts_with?("U").must_equal(false)
  end

  it "updates a moved submodule the superproject no longer matches" do
    main = tmp_path("git-movedsub")
    sub = tmp_path("git-movedsub-repo")
    build_submodule_fixture(main, sub)
    run!("cd #{sub} && echo two > sub.txt && git commit -qam 'sub commit 2'")
    newer = `git -C #{sub} rev-parse HEAD`.strip
    dest = tmp_path("git-movedsub-dest")
    run!("git clone -q #{main} #{dest} && cd #{dest} && " \
         "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always " \
         "git submodule update -q --init")
    # A submodule left at a commit the superproject does not pin is a local
    # modification, which hides the probe's status line; diff.ignoreSubmodules
    # is a repo setting a role can carry and makes the tree read clean while
    # `git submodule status` still prefixes '+'.
    run!("git -C #{dest}/sub -c protocol.file.allow=always fetch -q && git -C #{dest}/sub checkout -q #{newer} && " \
         "git -C #{dest} config diff.ignoreSubmodules all")
    `git -C #{dest} status --porcelain`.strip.must_equal("")
    `git -C #{dest} submodule status`.starts_with?("+").must_equal(true)

    result = PluginSpecHelper.run("git", {
      "repo" => main, "dest" => dest, "version" => "HEAD",
      "_environment" => FILE_PROTOCOL_ENV,
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    result["submodules_changed"].as_bool.must_equal(true)
    File.read(File.join(dest, "sub", "sub.txt")).strip.must_equal("one")
  end

  it "omits submodule update --remote when git's own usage line lacks it" do
    main = tmp_path("git-noremote-sub")
    sub = tmp_path("git-noremote-sub-repo")
    build_submodule_fixture(main, sub)
    run!("cd #{sub} && echo two > sub.txt && git commit -qam 'sub commit 2'")
    shim = tmp_path("git-noremote-shim")
    log = tmp_path("git-noremote-log")
    File.write(shim, "#!/bin/sh\n" \
                     "if [ \"$1\" = \"submodule\" ] && [ \"$2\" = \"update\" ] && [ \"$3\" = \"--help\" ]; then\n" \
                     "  echo '   or: git submodule [--quiet] update [--init] [--recursive] [--] [<path>...]' >&2\n" \
                     "  exit 1\n" \
                     "fi\n" \
                     "echo \"$@\" >> \"#{log}\"\n" \
                     "exec git \"$@\"\n")
    File.chmod(shim, 0o755)
    dest = tmp_path("git-noremote-dest")

    result = PluginSpecHelper.run("git", {
      "repo" => main, "dest" => dest, "executable" => shim,
      "track_submodules" => "yes", "_environment" => FILE_PROTOCOL_ENV,
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    update_line = File.read(log).lines.find { |entry| entry.starts_with?("submodule update") }
    update_line.wont_be_nil
    update_line.not_nil!.includes?("--remote").must_equal(false)
    File.read(File.join(dest, "sub", "sub.txt")).strip.must_equal("one")
  end
end
