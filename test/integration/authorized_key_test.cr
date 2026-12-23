require "../minitest_helper"

# The classic suite pre-created a shared spec/tmp in before_suite; the
# minitest suite gives every test its own tmp_path subtree instead.
private def tmp_path(name : String) : String
  PluginSpecHelper.tmp_path(name)
end

private RSA_KEY = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQC test@example.com"

describe "authorized_key plugin" do
  it "creates the file (and the .ssh dir itself, Ansible's single os.mkdir) and adds the key" do
    # Ansible's keyfile() does os.mkdir on the .ssh dir only - a
    # missing grandparent is a real "Failed to create directory" OSError
    # (verified live), so the spec's base dir must exist up front.
    base = tmp_path("authorized-key-create")
    `rm -rf #{base} && mkdir -p #{base}`
    path = File.join(base, ".ssh", "authorized_keys")

    result = PluginSpecHelper.run("authorized_key", {"path" => path, "key" => RSA_KEY})

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_include(RSA_KEY)
    File.info(File.join(base, ".ssh")).permissions.must_equal(File::Permissions.new(0o700))
  end

  it "no-ops on an empty key, without even creating the file (matches Ansible)" do
    # Real bug found benchmarking weareinteractive.users' own `key: "{{
    # user.authorized_keys | default([]) | join('\n') }}"` (empty
    # whenever a user has no authorized_keys set) - previously always
    # added a blank line and could never recognize it as already-present
    # on rerun (a blank line's key signature is nil, and blank lines are
    # filtered out of the comparison list before the signature check
    # runs), so it reported changed: true on every single run forever.
    # Ansible's own module doesn't even create the file for an
    # empty key - verified live against ansible-playbook.
    path = File.join(tmp_path("authorized-key-empty"), ".ssh", "authorized_keys")
    `rm -rf #{tmp_path("authorized-key-empty")}`

    result = PluginSpecHelper.run("authorized_key", {"path" => path, "key" => ""})
    result.as_h.has_key?("changed").must_equal(false)
    File.exists?(path).must_equal(false)

    result2 = PluginSpecHelper.run("authorized_key", {"path" => path, "key" => ""})
    result2.as_h.has_key?("changed").must_equal(false)
  end

  it "removes every existing key when exclusive=true and the key is empty (matches Ansible)" do
    path = tmp_path("authorized-key-empty-exclusive")
    `rm -rf #{tmp_path("authorized-key-empty-exclusive")}`
    File.write(path, "#{RSA_KEY}\nssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOkriex other@example\n")

    result = PluginSpecHelper.run("authorized_key", {
      "path" => path, "key" => "", "exclusive" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_equal("")
  end

  it "is idempotent when the key is already present" do
    path = tmp_path("authorized-key-idempotent")
    File.write(path, "#{RSA_KEY}\n")

    result = PluginSpecHelper.run("authorized_key", {"path" => path, "key" => RSA_KEY})

    # Ansible module sets NO changed at all on the idempotent path
    # (enforce_state only sets params['changed']=True on the do_write
    # paths); the executor backfills failed-then-changed, which is why
    # Ansible's registered shape there ends [..., keyfile, failed, changed]
    # (live-verified vs 2.19.11, round 992000's authorized_key_exists).
    result.as_h.has_key?("changed").must_equal(false)
    result["keyfile"].as_s.must_equal(path)
  end

  it "rewrites the line when only the trailing comment differs (Ansible compares the comment as part of the key tuple)" do
    path = tmp_path("authorized-key-comment")
    File.write(path, "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQC different-comment\n")

    result = PluginSpecHelper.run("authorized_key", {"path" => path, "key" => RSA_KEY})

    # Ansible module: parsed_new_key[:4] != existing_keys[blob][:4] - the
    # parsed comment is in that tuple, so a comment-only difference is a
    # real change (the old line is replaced by the new comment).
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_include("test@example.com")
    File.read(path).wont_include("different-comment")
  end

  it "removes the key when state=absent" do
    path = tmp_path("authorized-key-remove")
    File.write(path, "#{RSA_KEY}\nssh-ed25519 AAAAC3 other@host\n")

    result = PluginSpecHelper.run("authorized_key", {"path" => path, "key" => RSA_KEY, "state" => "absent"})

    result["changed"].as_bool.must_equal(true)
    content = File.read(path)
    content.wont_include("ssh-rsa")
    content.must_include("ssh-ed25519")
  end

  it "does not write to disk in check mode" do
    path = tmp_path("authorized-key-check-mode")
    File.delete(path) if File.exists?(path)

    result = PluginSpecHelper.run("authorized_key", {"path" => path, "key" => RSA_KEY, "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    File.exists?(path).must_equal(false)
  end

  it "resolves the keyfile path from a user's home directory (NSS) when no path override is given" do
    result = PluginSpecHelper.run("authorized_key", {"user" => "root", "key" => RSA_KEY, "_ansible_check_mode" => "true"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    # Ansible echoes the resolved path back as `keyfile` (its own
    # params["keyfile"] set by enforce_state); the `path` echo is the
    # raw `path:` param, i.e. JSON null when not given.
    result["keyfile"].as_s.must_equal("/root/.ssh/authorized_keys")
    result["path"].raw.must_be_nil
  end

  it "fails with a clear message when neither user nor path is given" do
    result = PluginSpecHelper.run("authorized_key", {"key" => RSA_KEY})

    result["failed"].as_bool.must_equal(true)
  end

  # Round 811277 (jtprogru.profile): a role default left a username that
  # doesn't exist on the host, and krikri silently "succeeded" by
  # inventing /home/<user>/.ssh/authorized_keys for it. Ansible's
  # keyfile() does a real pwd.getpwnam(user) and hard-fails instead.
  # All messages below verified live against ansible-playbook
  # (ansible.posix 2.1.0).
  it "fails like Ansible when the user doesn't exist and no path is given" do
    result = PluginSpecHelper.run("authorized_key", {
      "user" => "definitely-not-a-user-xyz", "key" => RSA_KEY,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Failed to lookup user definitely-not-a-user-xyz: \"getpwnam(): name not found: 'definitely-not-a-user-xyz'\""
    )
  end

  it "fails in check mode with Ansible's own check-mode message for a nonexistent user" do
    result = PluginSpecHelper.run("authorized_key", {
      "user" => "definitely-not-a-user-xyz", "key" => RSA_KEY, "_ansible_check_mode" => "true",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Either user must exist or you must provide full path to key file in check mode")
  end

  it "fails in normal mode even with an explicit path when the user doesn't exist (Ansible still does the lookup for ownership)" do
    path = File.join(tmp_path("authorized-key-explicit-no-user"), ".ssh", "authorized_keys")
    `rm -rf #{tmp_path("authorized-key-explicit-no-user")}`

    result = PluginSpecHelper.run("authorized_key", {
      "user" => "definitely-not-a-user-xyz", "path" => path, "key" => RSA_KEY,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Failed to lookup user definitely-not-a-user-xyz: \"getpwnam(): name not found: 'definitely-not-a-user-xyz'\""
    )
  end

  it "skips the user lookup entirely in check mode with an explicit path (Ansible's early return)" do
    path = File.join(tmp_path("authorized-key-explicit-cm"), ".ssh", "authorized_keys")
    `rm -rf #{tmp_path("authorized-key-explicit-cm")}`

    result = PluginSpecHelper.run("authorized_key", {
      "user" => "definitely-not-a-user-xyz", "path" => path, "key" => RSA_KEY, "_ansible_check_mode" => "true",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  end

  it "still succeeds for a user that genuinely exists, resolving the real NSS home" do
    result = PluginSpecHelper.run("authorized_key", {"user" => "root", "key" => RSA_KEY, "_ansible_check_mode" => "true"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["keyfile"].as_s.must_equal("/root/.ssh/authorized_keys")
  end

  # Ad-hoc CLI comparison sweep vs Ansible (2026-09-13):
  # ansible.posix.authorized_key returns its ENTIRE module.params dict
  # (with keyfile/changed merged in), so every effective parameter -
  # including defaulted (manage_dir/exclusive/validate_certs/follow) and
  # absent (comment/key_options/user -> JSON null) ones - is echoed back,
  # plus AnsibleModule.add_path_info's stat fields whenever the echoed
  # `path` param points at an existing file. Previously only
  # changed/msg/path/state came back.
  it "echoes the full effective parameter set plus file stat fields (Ansible module's exit_json(**params) shape)" do
    path = tmp_path("authorized-key-fields")
    File.write(path, "#{RSA_KEY}\n")

    result = PluginSpecHelper.run("authorized_key", {
      "path" => path, "key" => RSA_KEY,
      "key_options" => "no-port-forwarding", "comment" => "krikri test",
    })

    # Ansible module: key_options are part of the parsed-key comparison, so
    # adding them to an existing bare key is a real change - the line is
    # rewritten with the options prefix (plus the comment param).
    result["changed"].as_bool.must_equal(true)
    File.read(path).must_include("no-port-forwarding ssh-rsa #{RSA_KEY.split(" ")[1]} krikri test\n")
    result["user"].raw.must_be_nil
    result["key"].as_s.must_equal(RSA_KEY)
    result["path"].as_s.must_equal(path)
    result["keyfile"].as_s.must_equal(path)
    result["manage_dir"].as_bool.must_equal(true)
    result["key_options"].as_s.must_equal("no-port-forwarding")
    result["exclusive"].as_bool.must_equal(false)
    result["comment"].as_s.must_equal("krikri test")
    result["validate_certs"].as_bool.must_equal(true)
    result["follow"].as_bool.must_equal(false)
    result["msg"]?.must_be_nil
    result["uid"].as_i64.must_equal(File.info(path, follow_symlinks: false).owner_id.to_i64)
    result["gid"].as_i64.must_equal(File.info(path, follow_symlinks: false).group_id.to_i64)
    result["owner"].as_s.wont_be_empty
    result["group"].as_s.wont_be_empty
    result["mode"].as_s.must_match(/\A0[0-7]{3,4}\z/)
    result["state"].as_s.must_equal("file")
    result["size"].as_i64.must_equal("no-port-forwarding ssh-rsa #{RSA_KEY.split(" ")[1]} krikri test".bytesize + 1)
  end

  # podman-diff authorized_key_edge_cases (2026-09-15):
  # ansible.posix.authorized_key splits the key into lines, drops blank
  # and '#'-prefixed ones, and hard-fails on the FIRST line without a
  # known SSH2 key-type token ("invalid key specified:") - garbage is
  # never silently appended.
  it "fails with Ansible's invalid-key message on garbage key material" do
    path = tmp_path("authorized-key-invalid")
    `rm -rf #{tmp_path("authorized-key-invalid")}`

    result = PluginSpecHelper.run("authorized_key", {
      "path" => path, "key" => "krikri-not-a-key at all",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("invalid key specified: krikri-not-a-key at all")
    File.exists?(path).must_equal(false)
  end

  # round 825388 batch (lucasmaurice.users, jtprogru.hosts):
  # ansible.posix.authorized_key fetches a key that looks like a URL
  # (http/https/ftp/file) before line-splitting - "invalid key
  # specified: https://github.com/bob.keys" never happens on
  # Ansible. file:// is spec'd here (network-independent); the http(s)
  # path shares the same dispatch.
  it "fetches a file:// URL key instead of failing with invalid-key" do
    key_file = tmp_path("authorized-key-url-src")
    `rm -rf #{key_file}`
    File.write(key_file, RSA_KEY)
    path = tmp_path("authorized-key-url")
    `rm -rf #{tmp_path("authorized-key-url")}`

    PluginSpecHelper.run("authorized_key", {
      "path" => path, "key" => "file://#{key_file}",
    })

    File.read(path).must_include(RSA_KEY)
  end

  it "fails with a fetch error message when a file:// URL key is missing" do
    path = tmp_path("authorized-key-url-missing")
    `rm -rf #{tmp_path("authorized-key-url-missing")}`

    result = PluginSpecHelper.run("authorized_key", {
      "path" => path, "key" => "file://#{tmp_path("does-not-exist.keys")}",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Failed to fetch")
    File.exists?(path).must_equal(false)
  end

  it "accepts a multi-line key param, landing every key" do
    path = tmp_path("authorized-key-multi")
    `rm -rf #{tmp_path("authorized-key-multi")}`
    k1 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOkrim1 m1@example"
    k2 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOkrim2 m2@example"

    result = PluginSpecHelper.run("authorized_key", {
      "path" => path, "key" => "#{k1}\n#{k2}",
    })

    result["changed"].as_bool.must_equal(true)
    content = File.read(path)
    content.must_include(k1)
    content.must_include(k2)
  end

  it "honors exclusive=true by removing keys not in the new key set" do
    path = tmp_path("authorized-key-exclusive")
    `rm -rf #{tmp_path("authorized-key-exclusive")}`
    keep = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOkriex exclusive@example"

    PluginSpecHelper.run("authorized_key", {"path" => path, "key" => RSA_KEY})
    result = PluginSpecHelper.run("authorized_key", {
      "path" => path, "key" => keep, "exclusive" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    content = File.read(path)
    content.must_equal("#{keep}\n")
  end

  it "rewrites the line as '<key_options> <type> <blob> <comment>' when key_options is given" do
    path = tmp_path("authorized-key-options")
    `rm -rf #{tmp_path("authorized-key-options")}`

    result = PluginSpecHelper.run("authorized_key", {
      "path" => path, "key" => RSA_KEY,
      "key_options" => "command=\"echo hi\",no-pty",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(path).must_include("command=\"echo hi\",no-pty ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQC test@example.com")
  end

  it "returns the keyfile content diff in diff mode, between keyfile and changed" do
    # enforce_state's do_write branch fills params['diff'] with the
    # existing and the new file contents, both header'd by the resolved
    # keyfile; --diff prints it as "--- before: <keyfile>" / "+++ after:
    # <keyfile>" (live-verified vs ansible.posix 2.2.2 / ansible-core
    # 2.21.6). The key is inserted after keyfile and before changed.
    path = tmp_path("authorized-key-diff")
    `rm -rf #{tmp_path("authorized-key-diff")}`

    result = PluginSpecHelper.run("authorized_key", {
      "path" => path, "key" => RSA_KEY, "_ansible_diff" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    diff = result["diff"]
    diff["before_header"].as_s.must_equal(path)
    diff["after_header"].as_s.must_equal(path)
    diff["before"].as_s.must_equal("")
    diff["after"].as_s.must_equal("#{RSA_KEY}\n")
    keys = result.as_h.keys
    keys.index!("diff").must_equal(keys.index!("changed") - 1)

    # No write, no diff: enforce_state only builds the dict alongside a
    # real change, and non-diff runs never build it at all.
    again = PluginSpecHelper.run("authorized_key", {
      "path" => path, "key" => RSA_KEY, "_ansible_diff" => "true",
    })
    again.as_h.has_key?("diff").must_equal(false)
    plain = PluginSpecHelper.run("authorized_key", {
      "path" => tmp_path("authorized-key-no-diff"), "key" => RSA_KEY,
    })
    plain.as_h.has_key?("diff").must_equal(false)
  end
end
