require "../minitest_helper"
require "file_utils"

# The classic suite pre-created a shared spec/tmp in before_suite; the
# minitest suite gives every test its own tmp_path subtree instead
# (reposdir: wants the DIRECTORY, repo_path a file inside it).
private def repo_dir : String
  dir = PluginSpecHelper.tmp_path("repos")
  Dir.mkdir_p(dir)
  dir
end

private def repo_path(name : String) : String
  File.join(repo_dir, "#{name}.repo")
end

describe "yum_repository plugin" do
  it "writes a .repo file with keys sorted alphabetically and description as the name= field" do
    result = PluginSpecHelper.run("yum_repository", {
      "name"        => "epel",
      "description" => "EPEL YUM repo",
      "baseurl"     => "https://example.com/epel/$releasever/$basearch/",
      "gpgcheck"    => "true",
      "enabled"     => "true",
      "reposdir"    => repo_dir,
    })

    result["changed"].as_bool.must_equal(true)
    File.read(repo_path("epel")).must_equal(
      "[epel]\n" \
      "baseurl = https://example.com/epel/$releasever/$basearch/\n" \
      "enabled = 1\n" \
      "gpgcheck = 1\n" \
      "name = EPEL YUM repo\n" \
      "\n"
    )
  end

  it "reports changed: false on an idempotent rerun" do
    params = {
      "name"        => "idempotent",
      "description" => "Idempotent Repo",
      "baseurl"     => "https://example.com/repo",
      "reposdir"    => repo_dir,
    }
    PluginSpecHelper.run("yum_repository", params)

    result = PluginSpecHelper.run("yum_repository", params)

    result["changed"].as_bool.must_equal(false)
  end

  it "regenerates the section from scratch each run, dropping keys not passed this time (matches ansible-playbook, not a bug)" do
    PluginSpecHelper.run("yum_repository", {
      "name" => "regen", "description" => "d", "baseurl" => "https://example.com", "gpgcheck" => "true", "reposdir" => repo_dir,
    })

    PluginSpecHelper.run("yum_repository", {
      "name" => "regen", "description" => "d", "baseurl" => "https://example.com", "priority" => "10", "reposdir" => repo_dir,
    })

    content = File.read(repo_path("regen"))
    content.must_include("priority = 10")
    content.wont_include("gpgcheck")
  end

  it "writes to file: instead of name: when given" do
    PluginSpecHelper.run("yum_repository", {
      "name" => "myrepo", "description" => "d", "baseurl" => "https://example.com", "file" => "custom-file", "reposdir" => repo_dir,
    })

    File.exists?(repo_path("custom-file")).must_equal(true)
    File.exists?(repo_path("myrepo")).must_equal(false)
  end

  # Python's os.path.join drops everything before an absolute component, so
  # an absolute `file:` is used as-is (plus .repo) and reposdir is discarded
  # entirely - Crystal's File.join concatenates instead, which doubled the
  # reposdir onto the already-absolute path (issue #782).
  it "uses an absolute file: as-is instead of joining reposdir onto it" do
    abs_file = File.join(repo_dir, "absfile")

    PluginSpecHelper.run("yum_repository", {
      "name" => "absrepo", "description" => "d", "baseurl" => "https://example.com",
      "file" => abs_file, "reposdir" => repo_dir,
    })

    File.exists?("#{abs_file}.repo").must_equal(true)
    File.exists?(repo_path("absrepo")).must_equal(false)
  end

  # The module's diff dict always carries before_header/after_header keys
  # holding the BARE dest path - the callback adds the "before: "/
  # "after: " prefixes when it prints (CallbackBase._get_diff), so the
  # displayed header is `--- before: <path>` while the wire value is the
  # path alone (live-verified vs ansible-core 2.19.11 and 2.21.6).
  it "carries the bare dest path in the diff headers" do
    result = PluginSpecHelper.run("yum_repository", {
      "name" => "hdrtest", "description" => "d", "baseurl" => "https://example.com", "reposdir" => repo_dir,
    })

    expected_before = repo_path("hdrtest")
    expected_after = repo_path("hdrtest")
    result["diff"].as_h["before_header"].as_s.must_equal(expected_before)
    result["diff"].as_h["after_header"].as_s.must_equal(expected_after)
  end

  it "removes the file on state: absent" do
    PluginSpecHelper.run("yum_repository", {
      "name" => "toremove", "description" => "d", "baseurl" => "https://example.com", "reposdir" => repo_dir,
    })

    result = PluginSpecHelper.run("yum_repository", {"name" => "toremove", "state" => "absent", "reposdir" => repo_dir})

    result["changed"].as_bool.must_equal(true)
    File.exists?(repo_path("toremove")).must_equal(false)
  end

  it "reports changed: false for state: absent when the file doesn't exist" do
    result = PluginSpecHelper.run("yum_repository", {"name" => "never-existed", "state" => "absent", "reposdir" => repo_dir})

    result["changed"].as_bool.must_equal(false)
  end

  it "fails with a clear message when description is missing" do
    result = PluginSpecHelper.run("yum_repository", {"name" => "x", "baseurl" => "https://example.com", "reposdir" => repo_dir})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("description")
  end

  it "fails with a clear message when none of baseurl/mirrorlist/metalink is given" do
    result = PluginSpecHelper.run("yum_repository", {"name" => "x", "description" => "d", "reposdir" => repo_dir})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("baseurl")
  end

  it "space-joins list parameters like includepkgs on one line" do
    PluginSpecHelper.run("yum_repository", {
      "name"        => "listtest",
      "description" => "d",
      "baseurl"     => "https://example.com",
      "includepkgs" => "foo,bar",
      "reposdir"    => repo_dir,
    })

    File.read(repo_path("listtest")).must_include("includepkgs = foo bar")
  end

  # yum_repository's argument_spec spells the list option
  # `exclude(aliases=['excludepkgs'])`, and the module pops alias keys out of
  # the params dict before its write loop - so the value has to land under
  # `exclude` and the alias spelling must never render as a key of its own
  # in the .repo file.
  it "resolves excludepkgs: onto exclude: without leaking the alias key" do
    PluginSpecHelper.run("yum_repository", {
      "name"        => "aliastest",
      "description" => "d",
      "baseurl"     => "https://example.com",
      "excludepkgs" => "foo,bar",
      "reposdir"    => repo_dir,
    })

    content = File.read(repo_path("aliastest"))
    content.must_include("exclude = foo bar")
    content.wont_include("excludepkgs")
  end

  # baseurl/gpgkey are Ansible's own `type: list` params, joined with
  # a tab-indented continuation line rather than a space when there's more
  # than one - verified directly against real Python configparser output
  # (what Ansible's own module uses to write the file), not assumed.
  # A single value renders as a plain `key = value` line either way, with
  # no continuation - only multiple values trigger it.
  it "tab-continuation-joins multi-value baseurl/gpgkey, matching real configparser output" do
    PluginSpecHelper.run("yum_repository", {
      "name"        => "multitest",
      "description" => "d",
      "baseurl"     => "https://a.example.com,https://b.example.com",
      "gpgkey"      => "https://example.com/key1,https://example.com/key2",
      "reposdir"    => repo_dir,
    })

    content = File.read(repo_path("multitest"))
    content.must_include("baseurl = https://a.example.com\n\thttps://b.example.com\n")
    content.must_include("gpgkey = https://example.com/key1\n\thttps://example.com/key2\n")
  end

  it "renders a single-value baseurl/gpgkey without a continuation line" do
    PluginSpecHelper.run("yum_repository", {
      "name"        => "singletest",
      "description" => "d",
      "baseurl"     => "https://example.com",
      "gpgkey"      => "https://example.com/key1",
      "reposdir"    => repo_dir,
    })

    content = File.read(repo_path("singletest"))
    content.must_include("baseurl = https://example.com\n")
    content.must_include("gpgkey = https://example.com/key1\n")
  end

  # Ansible's check_type_list is a bare str.split(","): no trimming and no
  # dropped empty elements, so a folded YAML scalar's trailing newline
  # survives into the file. configparser rstrips that newline back on read,
  # so real Ansible reports changed on every rerun (issue #3006).
  it "preserves list-param whitespace and empty elements verbatim" do
    params = {
      "name"        => "verbatimlist",
      "description" => "d",
      "baseurl"     => "https://a.example.com/centos_9\n",
      "exclude"     => "a,,b,",
      "reposdir"    => repo_dir,
    }

    first = PluginSpecHelper.run("yum_repository", params)
    first["changed"].as_bool.must_equal(true)
    content = File.read(repo_path("verbatimlist"))
    content.must_include("baseurl = https://a.example.com/centos_9\n\t\n")
    content.must_include("exclude = a  b \n")

    second = PluginSpecHelper.run("yum_repository", params)
    second["changed"].as_bool.must_equal(true)
  end

  # A whole-span templated list (`baseurl: "{{ item.baseurl }}"`) reaches
  # the plugin as a native JSON array, not a comma-joined string. Splitting
  # the JSON text BasePlugin demotes it to wrote a malformed baseurl literal
  # that dnf rejected (issue #3198).
  it "writes native list params from whole-span templates like Ansible's check_type_list" do
    result = PluginSpecHelper.run_raw("yum_repository", {
      "name"        => JSON::Any.new("nativelist"),
      "description" => JSON::Any.new("d"),
      "baseurl"     => JSON::Any.new([JSON::Any.new("https://a.example.com"), JSON::Any.new("https://b.example.com")]),
      "gpgkey"      => JSON::Any.new([JSON::Any.new("https://example.com/key1"), JSON::Any.new("https://example.com/key2")]),
      "exclude"     => JSON::Any.new([JSON::Any.new("foo"), JSON::Any.new("bar")]),
      "includepkgs" => JSON::Any.new([JSON::Any.new("baz"), JSON::Any.new("qux")]),
      "reposdir"    => JSON::Any.new(repo_dir),
    })

    result["changed"].as_bool.must_equal(true)
    content = File.read(repo_path("nativelist"))
    content.must_include("baseurl = https://a.example.com\n\thttps://b.example.com\n")
    content.must_include("gpgkey = https://example.com/key1\n\thttps://example.com/key2\n")
    content.must_include("exclude = foo bar\n")
    content.must_include("includepkgs = baz qux\n")
    result["diff"].as_h["after"].as_s.must_include("baseurl = https://a.example.com\nhttps://b.example.com\n")
  end

  it "writes newly-added tuning knobs as plain key = value lines" do
    PluginSpecHelper.run("yum_repository", {
      "name"        => "knobstest",
      "description" => "d",
      "baseurl"     => "https://example.com",
      "cost"        => "500",
      "proxy"       => "http://proxy.example.com:8080",
      "sslverify"   => "false",
      "reposdir"    => repo_dir,
    })

    content = File.read(repo_path("knobstest"))
    content.must_include("cost = 500")
    content.must_include("proxy = http://proxy.example.com:8080")
    content.must_include("sslverify = 0")
  end

  # Ansible's argument_spec aliases are resolved to the canonical key and the
  # alias spelling never lands in the file as its own key (Ansible
  # pops aliases from the params dict before its write loop).
  it "resolves the excludepkgs alias to exclude" do
    PluginSpecHelper.run("yum_repository", {
      "name"        => "aliastest",
      "description" => "d",
      "baseurl"     => "https://example.com",
      "excludepkgs" => "kernel*,docker-*",
      "reposdir"    => repo_dir,
    })

    content = File.read(repo_path("aliastest"))
    content.must_include("exclude = kernel* docker-*")
    content.wont_include("excludepkgs")
  end

  it "resolves the TLS aliases (ca_cert/client_cert/client_key/validate_certs) to their canonical keys" do
    PluginSpecHelper.run("yum_repository", {
      "name"           => "tlstest",
      "description"    => "d",
      "baseurl"        => "https://example.com",
      "ca_cert"        => "/etc/pki/ca.crt",
      "client_cert"    => "/etc/pki/client.crt",
      "client_key"     => "/etc/pki/client.key",
      "validate_certs" => "false",
      "reposdir"       => repo_dir,
    })

    content = File.read(repo_path("tlstest"))
    content.must_include("sslcacert = /etc/pki/ca.crt")
    content.must_include("sslclientcert = /etc/pki/client.crt")
    content.must_include("sslclientkey = /etc/pki/client.key")
    content.must_include("sslverify = 0")
    content.wont_include("ca_cert")
    content.wont_include("client_cert")
    content.wont_include("client_key")
    content.wont_include("validate_certs")
  end

  # Two yum_repository tasks sharing one `file:` with different `name:`
  # sections is the normal main + source repo pattern (real role:
  # round900982 jaredledvina.sensu_go_ansible). Ansible's own module
  # merges via Python's configparser and converges to ok/ok on rerun;
  # overwriting the whole file with one section made both tasks report
  # changed: true on every rerun forever.
  it "merges a second section into a shared file instead of clobbering the first, converging on rerun" do
    params1 = {
      "name"        => "sensu_go",
      "description" => "Sensu Go main",
      "baseurl"     => "https://example.com/stable",
      "enabled"     => "true",
      "file"        => "shared",
      "reposdir"    => repo_dir,
    }
    params2 = {
      "name"        => "sensu_go-source",
      "description" => "Sensu Go source",
      "baseurl"     => "https://example.com/source",
      "enabled"     => "false",
      "file"        => "shared",
      "reposdir"    => repo_dir,
    }

    PluginSpecHelper.run("yum_repository", params1)
    PluginSpecHelper.run("yum_repository", params2)

    File.read(repo_path("shared")).must_equal(
      "[sensu_go]\n" \
      "baseurl = https://example.com/stable\n" \
      "enabled = 1\n" \
      "name = Sensu Go main\n" \
      "\n" \
      "[sensu_go-source]\n" \
      "baseurl = https://example.com/source\n" \
      "enabled = 0\n" \
      "name = Sensu Go source\n" \
      "\n"
    )

    PluginSpecHelper.run("yum_repository", params1)["changed"].as_bool.must_equal(false)
    PluginSpecHelper.run("yum_repository", params2)["changed"].as_bool.must_equal(false)
  end

  # A .repo file can also be hand-edited or managed by a role with other
  # repos already in it - Ansible's configparser-based rewrite
  # leaves those sections byte-for-byte alone.
  it "preserves an unrelated pre-existing section byte-for-byte when writing its own" do
    File.write(repo_path("preexisting"), "[unrelated]\nfoo = bar\ncomment = hand-edited\n\n[mine]\nbaseurl = https://old\nname = old\n\n")

    result = PluginSpecHelper.run("yum_repository", {
      "name"        => "mine",
      "description" => "Mine",
      "baseurl"     => "https://new",
      "file"        => "preexisting",
      "reposdir"    => repo_dir,
    })

    result["changed"].as_bool.must_equal(true)
    content = File.read(repo_path("preexisting"))
    content.must_include("[unrelated]\nfoo = bar\ncomment = hand-edited\n\n")
    content.must_include("[mine]\nbaseurl = https://new\nname = Mine\n\n")
    content.wont_include("https://old")

    PluginSpecHelper.run("yum_repository", {
      "name"        => "mine",
      "description" => "Mine",
      "baseurl"     => "https://new",
      "file"        => "preexisting",
      "reposdir"    => repo_dir,
    })["changed"].as_bool.must_equal(false)
  end

  # A single task whose own section already matches exactly must stay
  # idempotent now that the comparison is full-file vs full-file - the
  # pre-fix comparison accidentally converged only because the file ever
  # held just the one section.
  it "still reports changed: false on rerun when its own section matches and the file holds other sections" do
    File.write(repo_path("mixed"), "[other]\nbaseurl = https://example.com/other\nname = Other\n\n[exact]\nbaseurl = https://example.com/exact\nname = Exact\n\n")

    result = PluginSpecHelper.run("yum_repository", {
      "name"        => "exact",
      "description" => "Exact",
      "baseurl"     => "https://example.com/exact",
      "file"        => "mixed",
      "reposdir"    => repo_dir,
    })

    result["changed"].as_bool.must_equal(false)
    File.read(repo_path("mixed")).must_equal(
      "[other]\n" \
      "baseurl = https://example.com/other\n" \
      "name = Other\n" \
      "\n" \
      "[exact]\n" \
      "baseurl = https://example.com/exact\n" \
      "name = Exact\n" \
      "\n"
    )
  end

  # A present alias beats the canonical name when both are given -
  # ansible-core's _handle_aliases overwrite order (same convention stat.cr
  # verified against Ansible).
  it "lets a present alias win over the canonical name when both are given" do
    PluginSpecHelper.run("yum_repository", {
      "name"        => "bothtest",
      "description" => "d",
      "baseurl"     => "https://example.com",
      "exclude"     => "canonical-pkg",
      "excludepkgs" => "alias-pkg",
      "reposdir"    => repo_dir,
    })

    content = File.read(repo_path("bothtest"))
    content.must_include("exclude = alias-pkg")
    content.wont_include("canonical-pkg")
  end

  # Real ansible's yum_repository supports check mode: it reports the
  # same changed/diff result but never touches the target file (issue
  # #780 - krikri used to write the .repo file straight out under
  # --check because the plugin never read _ansible_check_mode).
  it "leaves the target file untouched in check mode while reporting changed: true" do
    result = PluginSpecHelper.run("yum_repository", {
      "name"                => "checkmode",
      "description"         => "d",
      "baseurl"             => "https://example.com",
      "reposdir"            => repo_dir,
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    File.exists?(repo_path("checkmode")).must_equal(false)
  end

  it "leaves the target file untouched in check mode on state: absent too" do
    PluginSpecHelper.run("yum_repository", {
      "name" => "checkabsent", "description" => "d", "baseurl" => "https://example.com", "reposdir" => repo_dir,
    })

    result = PluginSpecHelper.run("yum_repository", {
      "name"                => "checkabsent",
      "state"               => "absent",
      "reposdir"            => repo_dir,
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    File.exists?(repo_path("checkabsent")).must_equal(true)
  end

  it "reports changed: false in check mode when the file already matches" do
    PluginSpecHelper.run("yum_repository", {
      "name" => "checkidem", "description" => "d", "baseurl" => "https://example.com", "reposdir" => repo_dir,
    })

    result = PluginSpecHelper.run("yum_repository", {
      "name"                => "checkidem",
      "description"         => "d",
      "baseurl"             => "https://example.com",
      "reposdir"            => repo_dir,
      "_ansible_check_mode" => "true",
    })

    result["changed"].as_bool.must_equal(false)
  end

  # yum_repository goes through BasePlugin#apply_owner_group_mode - the
  # SHARED owner/group helper - so it is the direct regression target for
  # the helper itself, distinct from copy/get_url's inline attribute code.
  # Found benchmarking kilip.chezmoi (round900811): a present-but-empty
  # owner:/group: was silently treated as "no ownership change requested"
  # instead of failing like Ansible's basic.py, which only skips the
  # chown/chgrp when the param is None and fails the empty-name lookup
  # with "chown failed: failed to look up user " (basic.py:789,
  # trailing space) / "chgrp failed: failed to look up group "
  # (basic.py:830). Verified live against ansible-core 2.19.11.
  it "fails with Ansible's exact message when owner: is an explicit empty string (shared helper)" do
    result = PluginSpecHelper.run("yum_repository", {
      "name"        => "empty-owner",
      "description" => "d",
      "baseurl"     => "https://example.com",
      "owner"       => "",
      "reposdir"    => repo_dir,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chown failed: failed to look up user ")
  end

  it "fails with Ansible's exact message when group: is an explicit empty string (shared helper)" do
    result = PluginSpecHelper.run("yum_repository", {
      "name"        => "empty-group",
      "description" => "d",
      "baseurl"     => "https://example.com",
      "group"       => "",
      "reposdir"    => repo_dir,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chgrp failed: failed to look up group ")
  end

  # ansible-core 2.21.6's yum_repository deprecates every explicitly-passed
  # dnf-ineffective param from inside YumRepo.add() (the state=present
  # write path), one module.deprecate per param in the params dict's sorted
  # key order - live-verified vs 2.21.6 with the issue #929 repro playbook
  # (hint line, then one [DEPRECATION WARNING] for each of
  # http_caching/keepalive/mirrorlist_expire, on stderr even though the
  # task's later file-attribute step failed). krikri wrote the byte-
  # identical .repo file but dropped the warnings entirely.
  it "carries the dnf-ineffective param deprecations on the state=present result" do
    result = PluginSpecHelper.run("yum_repository", {
      "name"              => "deprecateme",
      "description"       => "d",
      "baseurl"           => "https://example.com",
      "http_caching"      => "packages",
      "keepalive"         => "true",
      "mirrorlist_expire" => "wkotyd",
      "reposdir"          => repo_dir,
    })

    result["_ansible_core_deprecations"].as_a.map(&.as_s).must_equal([
      "'http_caching' parameter is deprecated as it has no effect with dnf as an underlying package manager. " \
      "This feature will be removed from module 'yum_repository' in ansible-core version 2.22.",
      "'keepalive' parameter is deprecated as it has no effect with dnf as an underlying package manager. " \
      "This feature will be removed from module 'yum_repository' in ansible-core version 2.22.",
      "'mirrorlist_expire' parameter is deprecated as it has no effect with dnf as an underlying package manager. " \
      "This feature will be removed from module 'yum_repository' in ansible-core version 2.22.",
    ])
  end

  it "deprecates async with the removed-on-supported-systems wording" do
    result = PluginSpecHelper.run("yum_repository", {
      "name"        => "depasync",
      "description" => "d",
      "baseurl"     => "https://example.com",
      "async"       => "true",
      "reposdir"    => repo_dir,
    })

    result["_ansible_core_deprecations"].as_a.map(&.as_s).must_equal([
      "'async' parameter is deprecated as it has been removed on systems supported by ansible-core. " \
      "This feature will be removed from module 'yum_repository' in ansible-core version 2.22.",
    ])
  end

  # Deprecated is not the same as ignored: 2.21.6 still serializes the
  # param into its own `async = 1` / `async = 0` line (live-verified with
  # the issue #1442 repro under --diff) while it warns about it, so the
  # write path must render it like any other bool.
  it "writes the deprecated async param as async = 1/0 rather than dropping it" do
    enabled = PluginSpecHelper.run("yum_repository", {
      "name" => "async-on", "description" => "d", "baseurl" => "https://example.com",
      "async" => "true", "reposdir" => repo_dir,
    })
    enabled["changed"].as_bool.must_equal(true)
    File.read(repo_path("async-on")).must_equal(
      "[async-on]\n" \
      "async = 1\n" \
      "baseurl = https://example.com\n" \
      "name = d\n" \
      "\n"
    )

    PluginSpecHelper.run("yum_repository", {
      "name" => "async-off", "description" => "d", "baseurl" => "https://example.com",
      "async" => "false", "reposdir" => repo_dir,
    })
    File.read(repo_path("async-off")).must_include("async = 0\n")
  end

  # add()'s `if value is None: continue` sits BEFORE the deprecate branch,
  # and state=absent never reaches add() at all - so an unpassed param, an
  # explicit null and the absent state all stay silent.
  it "stays silent for state: absent, unpassed and explicitly-null deprecated params" do
    PluginSpecHelper.run("yum_repository", {
      "name" => "depsilent", "description" => "d", "baseurl" => "https://example.com",
      "http_caching" => "packages", "reposdir" => repo_dir,
    })

    absent = PluginSpecHelper.run("yum_repository", {
      "name" => "depsilent", "state" => "absent", "http_caching" => "packages", "reposdir" => repo_dir,
    })
    absent["_ansible_core_deprecations"]?.must_be_nil

    nulled = PluginSpecHelper.run_raw("yum_repository", {
      "name"         => JSON::Any.new("depnull"),
      "description"  => JSON::Any.new("d"),
      "baseurl"      => JSON::Any.new("https://example.com"),
      "http_caching" => JSON::Any.new(nil),
      "reposdir"     => JSON::Any.new(repo_dir),
    })
    nulled["_ansible_core_deprecations"]?.must_be_nil
  end

  # Issue #2580: real ansible compares configparser's SORTED dump of the file
  # before and after the rewrite, not the raw bytes - so a hand-edited file
  # whose values already match is an unchanged ok and is never rewritten
  # (comments, spacing and key order included).
  it "leaves a hand-edited file byte-for-byte alone and reports changed: false when its values match" do
    original = "# managed by hand\n[hand]\nname=Hand edited\nbaseurl=https://hand.example.invalid/\ngpgcheck=0\n# trailing note\n"
    File.write(repo_path("hand"), original)

    result = PluginSpecHelper.run("yum_repository", {
      "name"        => "hand",
      "description" => "Hand edited",
      "baseurl"     => "https://hand.example.invalid/",
      "gpgcheck"    => "false",
      "reposdir"    => repo_dir,
    })

    result["changed"].as_bool.must_equal(false)
    File.read(repo_path("hand")).must_equal(original)
  end

  # Issue #2580: YumRepo.dump (what the module registers as `diff` and prints
  # under --diff) sorts sections and keys, separates them with one blank line
  # and renders a multi-line value with a BARE newline - the tab-indented
  # continuation is only in configparser's writer output.
  it "sorts the diff payload and renders a multi-value baseurl without the file's tab" do
    result = PluginSpecHelper.run("yum_repository", {
      "name"        => "difflist",
      "description" => "d",
      "baseurl"     => "https://a.example.com,https://b.example.com",
      "reposdir"    => repo_dir,
    })

    result["diff"].as_h["after"].as_s.must_equal(
      "[difflist]\nbaseurl = https://a.example.com\nhttps://b.example.com\nname = d\n\n"
    )
    File.read(repo_path("difflist")).must_include("baseurl = https://a.example.com\n\thttps://b.example.com\n")
  end

  # Issue #2580: configparser's add() removes and re-adds the touched section,
  # so in a shared file it moves to the END (the untouched sections keep their
  # own order).
  it "moves a re-touched section to the end of its file" do
    File.write(repo_path("order"),
      "[one]\nbaseurl = https://one.example.com\nname = One\n\n" \
      "[two]\nbaseurl = https://two.example.com\nname = Two\n\n")

    PluginSpecHelper.run("yum_repository", {
      "name"        => "one",
      "description" => "One changed",
      "baseurl"     => "https://one2.example.com",
      "file"        => "order",
      "reposdir"    => repo_dir,
    })

    File.read(repo_path("order")).must_equal(
      "[two]\nbaseurl = https://two.example.com\nname = Two\n\n" \
      "[one]\nbaseurl = https://one2.example.com\nname = One changed\n\n"
    )
  end

  # Issue #2580: state=absent removes only its section; the file survives while
  # another section is left in it.
  it "removes only its own section on state: absent" do
    File.write(repo_path("multi"),
      "[one]\nbaseurl = https://one.example.com\nname = One\n\n" \
      "[two]\nbaseurl = https://two.example.com\nname = Two\n\n")

    result = PluginSpecHelper.run("yum_repository", {
      "name" => "one", "file" => "multi", "state" => "absent", "reposdir" => repo_dir,
    })

    result["changed"].as_bool.must_equal(true)
    File.read(repo_path("multi")).must_equal("[two]\nbaseurl = https://two.example.com\nname = Two\n\n")
  end

  # Issue #2580: add() skips every None value before it reaches configparser,
  # so an explicit null is never written as `gpgcheck = 0` or `gpgkey = `.
  it "skips explicitly-null option values instead of writing empty or 0" do
    result = PluginSpecHelper.run_raw("yum_repository", {
      "name"        => JSON::Any.new("nulls"),
      "description" => JSON::Any.new("d"),
      "baseurl"     => JSON::Any.new("https://example.com"),
      "gpgkey"      => JSON::Any.new(nil),
      "gpgcheck"    => JSON::Any.new(nil),
      "exclude"     => JSON::Any.new(nil),
      "reposdir"    => JSON::Any.new(repo_dir),
    })

    result["changed"].as_bool.must_equal(true)
    File.read(repo_path("nulls")).must_equal("[nulls]\nbaseurl = https://example.com\nname = d\n\n")
  end

  # Issue #2580: `if (file := yum_repo_params.pop("file")) is None` - an
  # explicit null falls back to name, exactly like an omitted file:.
  it "falls back to name when file: is an explicit null" do
    PluginSpecHelper.run_raw("yum_repository", {
      "name"        => JSON::Any.new("nullfile"),
      "description" => JSON::Any.new("d"),
      "baseurl"     => JSON::Any.new("https://example.com"),
      "file"        => JSON::Any.new(nil),
      "reposdir"    => JSON::Any.new(repo_dir),
    })

    File.exists?(repo_path("nullfile")).must_equal(true)
    File.exists?(File.join(repo_dir, ".repo")).must_equal(false)
  end

  # Issue #2580: set_fs_attributes_if_different runs on an existing dest even
  # when the content already matched, so a mode: difference is its own
  # changed: true.
  it "reports a mode-only difference as changed and applies it" do
    params = {
      "name" => "modetest", "description" => "d", "baseurl" => "https://example.com", "reposdir" => repo_dir,
    }
    PluginSpecHelper.run("yum_repository", params)
    File.chmod(repo_path("modetest"), 0o600)

    result = PluginSpecHelper.run("yum_repository", params.merge({"mode" => "0640"}))

    result["changed"].as_bool.must_equal(true)
    (File.info(repo_path("modetest")).permissions.value & 0o777).must_equal(0o640)
  end

  # ... and under --check it still REPORTS the drift, without applying it.
  it "reports a mode drift under check mode without applying it" do
    params = {
      "name" => "modecheck", "description" => "d", "baseurl" => "https://example.com", "mode" => "0640", "reposdir" => repo_dir,
    }
    PluginSpecHelper.run("yum_repository", params)
    File.chmod(repo_path("modecheck"), 0o644)

    result = PluginSpecHelper.run("yum_repository", params.merge({
      "mode"                => "0600",
      "_ansible_check_mode" => "true",
    }))

    result["changed"].as_bool.must_equal(true)
    (File.info(repo_path("modecheck")).permissions.value & 0o777).must_equal(0o644)
  end

  # Issue #2580: real writes with open(dest, 'w'), so a fresh file gets
  # 0666 & ~umask - not a hard-coded 0644.
  it "creates the .repo file with 0666 & ~umask" do
    PluginSpecHelper.run("yum_repository", {
      "name" => "umasktest", "description" => "d", "baseurl" => "https://example.com", "reposdir" => repo_dir,
    }, umask: 0o077)

    (File.info(repo_path("umasktest")).permissions.value & 0o777).must_equal(0o600)
  end

  # Issue #2580: save() wraps the open() failure in fail_json(msg=...,
  # details=str(ex), exception=ex) - it never creates the missing parent
  # directory, and the [ERROR] block carries "<msg>: <errno>".
  it "fails with real's Problems handling file shape when the dest parent is missing" do
    dest = File.join(repo_dir, "sub/parentless.repo")
    result = PluginSpecHelper.run("yum_repository", {
      "name"        => "parentless",
      "description" => "d",
      "baseurl"     => "https://example.com",
      "file"        => "sub/parentless",
      "reposdir"    => repo_dir,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Problems handling file '#{dest}'.")
    result["details"].as_s.must_equal("[Errno 2] No such file or directory: '#{dest}'")
    result["_ansible_error_detail"].as_s.must_equal("Problems handling file '#{dest}': [Errno 2] No such file or directory: '#{dest}'")
    File.exists?(File.join(repo_dir, "sub")).must_equal(false)
  end

  # Issue #2580: configparser's read errors are uncaught in the module, so they
  # surface as the module-crash shape ("Task failed: Module failed: <str(ex)>").
  it "crashes with configparser's duplicate-section wording" do
    File.write(repo_path("dup"), "[dup]\nname = D\n\n[dup]\nname = D2\n")

    result = PluginSpecHelper.run("yum_repository", {
      "name" => "dup", "description" => "d", "baseurl" => "https://example.com", "reposdir" => repo_dir,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Task failed: Module failed: While reading from '#{repo_path("dup")}' [line  4]: section 'dup' already exists"
    )
  end

  it "crashes with configparser's parsing-error wording for a malformed line" do
    File.write(repo_path("bad"), "not a section\nfoo\n")

    result = PluginSpecHelper.run("yum_repository", {
      "name" => "bad", "description" => "d", "baseurl" => "https://example.com", "reposdir" => repo_dir,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Task failed: Module failed: File contains no section headers.\n" \
      "file: '#{repo_path("bad")}', line: 1\n'not a section\\n'"
    )
  end

  # Issue #2580: set_mode_if_different resolves a symbolic mode against the
  # current bits, so `u+x` on an already-executable file is an unchanged ok
  # while it is a change (and a chmod) on a plain 0644 one.
  it "reports a symbolic mode change only when the resolved bits differ" do
    params = {
      "name" => "symmode", "description" => "d", "baseurl" => "https://example.com", "reposdir" => repo_dir,
    }
    PluginSpecHelper.run("yum_repository", params)
    File.chmod(repo_path("symmode"), 0o644)

    applied = PluginSpecHelper.run("yum_repository", params.merge({"mode" => "u+x"}))
    applied["changed"].as_bool.must_equal(true)
    (File.info(repo_path("symmode")).permissions.value & 0o777).must_equal(0o744)

    repeated = PluginSpecHelper.run("yum_repository", params.merge({"mode" => "u+x"}))
    repeated["changed"].as_bool.must_equal(false)
  end

  # Issue #2580: an unparseable symbolic clause is fail_json(msg='mode must be
  # in octal or symbolic form', details='bad symbolic permission for mode:
  # <clause>') - never a silent chmod(1) failure.
  it "fails with real's invalid-symbolic-mode shape" do
    result = PluginSpecHelper.run("yum_repository", {
      "name" => "badmode", "description" => "d", "baseurl" => "https://example.com",
      "mode" => "bogus", "reposdir" => repo_dir,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("mode must be in octal or symbolic form")
    result["details"].as_s.must_equal("bad symbolic permission for mode: bogus")
  end
end
