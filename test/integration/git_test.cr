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
