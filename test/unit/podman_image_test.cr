require "../minitest_helper"
require "../../src/krikri/plugin_helpers/podman_image"
require "../../src/krikri/playbook_parser"
require "../../src/krikri/plugin_manager"
require "../../src/krikri/module_utils_deprecations"

# Unit-tests the podman_image reference/creds logic; execution needs a
# real podman host, the command shapes don't.
describe Krikri::PluginHelpers::PodmanImage do
  describe ".split_reference" do
    it "appends the tag to a bare name" do
      Krikri::PluginHelpers::PodmanImage.split_reference("docker.io/library/nginx", "alpine")
        .must_equal({name: "docker.io/library/nginx", tag: "alpine",
                     image_name: "docker.io/library/nginx:alpine"})
    end

    # Issue #2415: the argument spec's `tag` default of "latest" is what real
    # gives a task that names a bare image, so the failed pull's message, the
    # "Pulled image" action and every podman call carry `<name>:latest`.
    it "defaults the tag to latest when the task names none" do
      Krikri::PluginHelpers::PodmanImage.split_reference("grafana/grafana", nil)
        .must_equal({name: "grafana/grafana", tag: "latest", image_name: "grafana/grafana:latest"})
    end

    it "leaves names with their own tag alone" do
      Krikri::PluginHelpers::PodmanImage.split_reference("docker.io/library/nginx:1.25", "latest")
        .must_equal({name: "docker.io/library/nginx", tag: "1.25",
                     image_name: "docker.io/library/nginx:1.25"})
    end

    it "leaves digest references alone" do
      Krikri::PluginHelpers::PodmanImage.split_reference("quay.io/org/img@sha256:abcdef", nil)
        .must_equal({name: "quay.io/org/img", tag: "sha256:abcdef",
                     image_name: "quay.io/org/img@sha256:abcdef"})
    end

    # parse_repository_tag only splits the last ":" when what follows it is
    # not a path element, so a registry port stays part of the repository name.
    it "keeps a registry port in the name" do
      Krikri::PluginHelpers::PodmanImage.split_reference("localhost:5000/grafana/grafana", nil)
        .must_equal({name: "localhost:5000/grafana/grafana", tag: "latest",
                     image_name: "localhost:5000/grafana/grafana:latest"})
    end
  end

  # podman_image.py push_image()'s destination formatting, live-verified
  # against 2.21.6 + containers.podman 1.17.0: the transport rules, the
  # org-repository rule that appends the image name, and the nil-vs-empty
  # distinction the module's "Destination must be a full URL" guard turns on
  # (issue #2634).
  describe ".push_destination" do
    it "defaults to the image reference" do
      Krikri::PluginHelpers::PodmanImage.push_destination("quay.io/acme/img", "quay.io/acme/img:1", nil, nil)
        .must_equal("quay.io/acme/img:1")
    end

    it "keeps a full destination" do
      Krikri::PluginHelpers::PodmanImage.push_destination("quay.io/acme/img", "quay.io/acme/img:1",
        "/tmp/pushed", nil).must_equal("/tmp/pushed")
    end

    it "appends the image name to an org-only repository" do
      Krikri::PluginHelpers::PodmanImage.push_destination("quay.io/acme/img", "quay.io/acme/img:1",
        "quay.io/acme", nil).must_equal("quay.io/acme/quay.io/acme/img:1")
    end

    it "leaves a single-path destination alone" do
      Krikri::PluginHelpers::PodmanImage.push_destination("quay.io/acme/img", "quay.io/acme/img:1",
        "pushed", nil).must_equal("pushed")
    end

    it "formats the dir transport" do
      Krikri::PluginHelpers::PodmanImage.push_destination("quay.io/acme/img", "quay.io/acme/img:1",
        "/tmp/pushed", "dir").must_equal("dir:/tmp/pushed")
    end

    it "formats the docker transport with a double slash" do
      Krikri::PluginHelpers::PodmanImage.push_destination("quay.io/acme/img", "quay.io/acme/img:1",
        "quay.io/other/img:1", "docker").must_equal("docker://quay.io/other/img:1")
    end

    it "puts the image name inside the ostree destination" do
      Krikri::PluginHelpers::PodmanImage.push_destination("quay.io/acme/img", "quay.io/acme/img:1",
        "repo", "ostree").must_equal("ostree:quay.io/acme/img@repo")
    end

    it "defaults the docker-daemon tag to latest" do
      Krikri::PluginHelpers::PodmanImage.push_destination("quay.io/acme/img", "quay.io/acme/img:1",
        "quay.io/other/img", "docker-daemon").must_equal("docker-daemon:quay.io/other/img:latest")
    end

    it "keeps an explicit docker-daemon tag" do
      Krikri::PluginHelpers::PodmanImage.push_destination("quay.io/acme/img", "quay.io/acme/img:1",
        "quay.io/other/img:2", "docker-daemon").must_equal("docker-daemon:quay.io/other/img:2")
    end

    it "passes an explicitly empty destination through" do
      Krikri::PluginHelpers::PodmanImage.push_destination("quay.io/acme/img", "quay.io/acme/img:1", "", nil)
        .must_equal("")
    end
  end
end

describe "containers.podman.podman_image resolution" do
  it "resolves the FQCN and strips the containers.podman prefix" do
    task = Krikri::PlaybookParser.parse_string(
      "- name: Loop test play\n" \
      "  hosts: all\n" \
      "  tasks:\n" \
      "    - name: t\n" \
      "      containers.podman.podman_image:\n" \
      "        name: nginx\n"
    ).plays[0].tasks[0]
    task.module_name.must_equal("containers.podman.podman_image")
    Krikri::PluginManager.simple_plugin_name("containers.podman.podman_image").must_equal("podman_image")
  end

  # Issue #2197: smlloyd.minio_podman writes the bare `podman_image:` and
  # real resolves it against the installed collection and RUNS the module.
  # Pre-fix the resolver only tried the collections listed in
  # MODULE_SEARCH_COLLECTIONS, none matched, and the task was dropped as
  # "uses unimplemented plugin" (a silent skip) even though the plugin
  # existed - which also skipped the role's `when: image_pulled.changed`
  # successor task instead of stopping the play at the failure.
  it "resolves the bare short name to the containers.podman FQCN" do
    task = Krikri::PlaybookParser.parse_string(
      "- name: Bare name play\n" \
      "  hosts: all\n" \
      "  tasks:\n" \
      "    - name: t\n" \
      "      podman_image:\n" \
      "        name: nginx\n"
    ).plays[0].tasks[0]
    task.module_name.must_equal("containers.podman.podman_image")
    task.unavailable_module.must_be_nil
    Krikri::PluginManager.simple_plugin_name(task.module_name).must_equal("podman_image")
  end
end

# Registered-result shape parity for podman_image, live-verified against
# ansible-core 2.19.11 + containers.podman 1.17.0: the module's own
# result dict is changed/actions/podman_actions/image/stdout (then
# Ansible's own stdout_lines and failed), with no msg at all on success.
describe "podman_image result shape" do
  # These drive real `podman image ls`/`inspect`/`rmi` against the host's one
  # shared image store, so they follow the docker_compose_v2/docker_container
  # live-spec convention: off by default (KRIKRI_DOCKER_TESTS=1 enables them)
  # and serialized, since another podman client holding the storage lock can
  # stretch a run past the 60s plugin ceiling and fail the suite spuriously.
  serial!

  def podman_available? : Bool
    PluginSpecHelper.run("podman_image", {
      "name" => "krikri-pi-nosuchimage-#{Process.pid}", "state" => "absent",
    })["failed"]?.try(&.as_bool) == false
  end

  def tag_alpine(target : String) : Bool
    Process.run("podman", ["tag", "docker.io/library/alpine:latest", target],
      output: Process::Redirect::Close, error: Process::Redirect::Close).success?
  end

  # containers.podman 1.17.0's podman_image.py imports to_native from the
  # deprecated ansible.module_utils._text path (line 438), and real's
  # controller appends the matching `deprecations` entry after the
  # module's own keys (live-verified against ansible-core 2.21.6: the
  # registered result carries it). The engine's wire also carries the
  # console-text twin its Display consumes. A controller without that
  # collection, or a release that migrated the import, gets the bare
  # module shape, so the expectation follows the installed payload exactly
  # like the plugin does.
  def podman_image_result_keys : Array(String)
    keys = ["changed", "actions", "podman_actions", "image", "stdout", "stdout_lines", "failed"]
    if Krikri::ModuleUtilsDeprecations.text_import_deprecation_result_entries("podman_image").present?
      keys << "deprecations"
      keys << "_ansible_core_deprecations"
    end
    keys
  end

  # Issue #2634: the module's call sequence is part of its RESULT
  # (podman_actions) and real's find_image() probes four times before
  # present() decides anything - `image exists`, a discarded `inspect`, the
  # `image ls --format json` list that becomes the result's `image`, then a
  # second `inspect` for the arch filter. krikri ran `image ls` + `inspect`
  # only and concatenated both into `image`. Live-verified against 2.21.6 +
  # containers.podman 1.17.0.
  it "reports find_image()'s four probes for a present image", tags: :docker do
    skip_unless_live_docker
    skip "podman not available" unless podman_available?
    skip "alpine image not present locally" unless tag_alpine("docker.io/library/krikri-pi-seq:1")
    begin
      result = PluginSpecHelper.run("podman_image", {
        "name" => "docker.io/library/krikri-pi-seq", "tag" => "1",
      })
      reference = "docker.io/library/krikri-pi-seq:1"
      podman_args(result).must_equal([
        "image exists #{reference}",
        "inspect #{reference} --format json",
        "image ls #{reference} --format json",
        "inspect #{reference} --format json",
      ])
      # `image` is that ls list and nothing else - the old concatenation
      # appended the inspect output, doubling it. The list's own size depends
      # on how many names the host's image carries, so it is measured here.
      result["image"].as_a.size.must_equal(image_ls_entry_count(reference))
    ensure
      Process.run("podman", ["rmi", "-f", "docker.io/library/krikri-pi-seq:1"],
        output: Process::Redirect::Close, error: Process::Redirect::Close)
    end
  end

  # Issue #2634: absent() probes the image AND the plain-ID list, then wraps
  # the removal in --force only when the task asked for it (krikri passed
  # `-f` unconditionally, which also removed images still in use - the next
  # test pins what that changed).
  it "reports absent()'s probes and an unforced rmi", tags: :docker do
    skip_unless_live_docker
    skip "podman not available" unless podman_available?
    skip "alpine image not present locally" unless tag_alpine("docker.io/library/krikri-pi-seq2:1")
    begin
      result = PluginSpecHelper.run("podman_image", {
        "name" => "docker.io/library/krikri-pi-seq2", "tag" => "1", "state" => "absent",
      })
      reference = "docker.io/library/krikri-pi-seq2:1"
      podman_args(result).must_equal([
        "image exists #{reference}",
        "inspect #{reference} --format json",
        "image ls #{reference} --format json",
        "inspect #{reference} --format json",
        "image ls --quiet --no-trunc",
        "rmi #{reference}",
      ])
    ensure
      Process.run("podman", ["rmi", "-f", "docker.io/library/krikri-pi-seq2:1"],
        output: Process::Redirect::Close, error: Process::Redirect::Close)
    end
  end

  # Issue #2634: the removal is podman's own `rmi`, so `--force` rides at the
  # END of the argv and only when the task asked for it - krikri always
  # passed `-f` in front of the reference, which also removed images a
  # container still used. Live-verified against 2.21.6 + containers.podman
  # 1.17.0.
  it "appends --force to the rmi only when force is set", tags: :docker do
    skip_unless_live_docker
    skip "podman not available" unless podman_available?
    skip "alpine image not present locally" unless tag_alpine("docker.io/library/krikri-pi-seq4:1")
    begin
      result = PluginSpecHelper.run("podman_image", {
        "name" => "docker.io/library/krikri-pi-seq4", "tag" => "1", "state" => "absent", "force" => "true",
      })
      reference = "docker.io/library/krikri-pi-seq4:1"
      podman_args(result).last.must_equal("rmi #{reference} --force")
    ensure
      Process.run("podman", ["rmi", "-f", "docker.io/library/krikri-pi-seq4:1"],
        output: Process::Redirect::Close, error: Process::Redirect::Close)
    end
  end

  # Issue #2634: password is no_log, and real's remove_values runs over the
  # WHOLE result, so a successful `--creds user:password` pull reports the
  # credential as `user:********` inside podman_actions. Hermetic: the
  # executable is a stub, so this needs no daemon.
  it "censors a no_log password inside the reported podman_actions" do
    stub = PluginSpecHelper.tmp_path("podman-censor-stub")
    File.write(stub, <<-'SH')
      #!/bin/sh
      if [ "$1" = "image" ] && [ "$2" = "exists" ]; then exit 1; fi
      if [ "$1" = "image" ] && [ "$2" = "ls" ]; then printf '%s\n' '[]'; exit 0; fi
      if [ "$1" = "pull" ]; then printf '%s\n' '1111222233334444'; exit 0; fi
      if [ "$1" = "inspect" ]; then printf '%s\n' '[{"Id": "1111222233334444"}]'; exit 0; fi
      exit 0
      SH
    File.chmod(stub, 0o755)
    result = PluginSpecHelper.run("podman_image", {
      "name"       => "docker.io/library/krikri-pi-censor",
      "executable" => stub,
      "username"   => "user",
      "password"   => "zzqqxx",
    })
    result["failed"].as_bool.must_equal(false)
    result["podman_actions"].as_a.map(&.as_s).must_equal([
      "#{stub} image exists docker.io/library/krikri-pi-censor:latest",
      "#{stub} pull docker.io/library/krikri-pi-censor:latest -q --creds user:********",
      "#{stub} inspect 1111222233334444 --format json",
    ])
  end

  # The entry count `podman image ls <ref> --format json` reports on this
  # host (one per name the image carries), which is what real's `image` key
  # holds.
  def image_ls_entry_count(reference : String) : Int32
    output = IO::Memory.new
    Process.run("podman", ["image", "ls", reference, "--format", "json"], output: output,
      error: Process::Redirect::Close)
    JSON.parse(output.to_s).as_a.size
  end

  # The recorded command lines without the executable, whose absolute path
  # depends on the host.
  def podman_args(result : JSON::Any) : Array(String)
    result["podman_actions"].as_a.map(&.as_s).map { |line| line.sub(/\A\S*podman /, "") }
  end

  it "matches Ansible's absent-and-missing key set and order", tags: :docker do
    skip_unless_live_docker
    skip "podman not available" unless podman_available?
    result = PluginSpecHelper.run("podman_image", {
      "name" => "docker.io/library/krikri-pi-shape-gone-#{Process.pid}", "state" => "absent",
    })
    result.as_h.keys.to_a.must_equal(podman_image_result_keys)
    result["changed"].as_bool.must_equal(false)
    result["image"].as_h.empty?.must_equal(true)
    result["podman_actions"].as_a.map(&.as_s).first.ends_with?("image exists docker.io/library/krikri-pi-shape-gone-#{Process.pid}:latest").must_equal(true)
  end

  it "matches Ansible's present key set and order", tags: :docker do
    skip_unless_live_docker
    skip "podman not available" unless podman_available?
    skip "alpine image not present locally" unless tag_alpine("docker.io/library/krikri-pi-shape:1")
    begin
      result = PluginSpecHelper.run("podman_image", {
        "name" => "docker.io/library/krikri-pi-shape", "tag" => "1",
      })
      result.as_h.keys.to_a.must_equal(podman_image_result_keys)
      result["changed"].as_bool.must_equal(false)
      result["actions"].as_a.must_be_empty
      result["image"].as_a.wont_be_empty
    ensure
      Process.run("podman", ["rmi", "-f", "docker.io/library/krikri-pi-shape:1"],
        output: Process::Redirect::Close, error: Process::Redirect::Close)
    end
  end

  it "matches Ansible's removed key set and order", tags: :docker do
    skip_unless_live_docker
    skip "podman not available" unless podman_available?
    skip "alpine image not present locally" unless tag_alpine("docker.io/library/krikri-pi-shape2:1")
    begin
      result = PluginSpecHelper.run("podman_image", {
        "name" => "docker.io/library/krikri-pi-shape2", "tag" => "1", "state" => "absent",
      })
      result.as_h.keys.to_a.must_equal(podman_image_result_keys)
      result["changed"].as_bool.must_equal(true)
      result["actions"].as_a.map(&.as_s).must_equal(["Removed image docker.io/library/krikri-pi-shape2"])
      result["image"].as_h["state"].as_s.must_equal("Deleted")
    ensure
      Process.run("podman", ["rmi", "-f", "docker.io/library/krikri-pi-shape2:1"],
        output: Process::Redirect::Close, error: Process::Redirect::Close)
    end
  end

  # Issue #2197: a failed pull is msg-only in the pinned 1.17.0 release
  # (fail_json(msg="Failed to pull image {image_name}")) - podman's own
  # stderr never reaches the message and no stderr/stdout key is added
  # (live-verified vs 2.21.6 + containers.podman 1.17.0). The tag cannot
  # exist, so the pull fails on every machine and offline alike.
  it "fails a pull with real's msg-only result", tags: :docker do
    skip_unless_live_docker
    skip "podman not available" unless podman_available?
    reference = "docker.io/library/krikri-pi-pull:#{Process.pid}"
    result = PluginSpecHelper.run("podman_image", {
      "name" => "docker.io/library/krikri-pi-pull", "tag" => Process.pid.to_s,
    })
    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Failed to pull image #{reference}")
    result["stderr"]?.must_be_nil
    result["stdout"]?.must_be_nil
  end

  # Issue #2199: containers.podman 1.17.0 declares supports_check_mode=True and
  # gates only the pull itself on `not module.check_mode` - so --check records
  # the "Pulled image" action and forces changed: true without running podman
  # pull at all, and the image key keeps the module's initial empty dict
  # (real's find_image() finds nothing and never assigns it). Live-verified
  # against 2.21.6 + containers.podman 1.17.0 at -v:
  # {"actions": ["Pulled image <ref>"], "changed": true, "image": {},
  #  "stdout": "", "stdout_lines": []}
  it "reports a would-be pull without pulling under check mode", tags: :docker do
    skip_unless_live_docker
    skip "podman not available" unless podman_available?
    reference = "docker.io/library/krikri-pi-check:#{Process.pid}"
    result = PluginSpecHelper.run("podman_image", {
      "name"                => "docker.io/library/krikri-pi-check",
      "tag"                 => Process.pid.to_s,
      "_ansible_check_mode" => "True",
    })
    result["failed"].as_bool.must_equal(false)
    result["changed"].as_bool.must_equal(true)
    result["actions"].as_a.map(&.as_s).must_equal(["Pulled image #{reference}"])
    result["image"].as_h.empty?.must_equal(true)
    result["podman_actions"].as_a.map(&.as_s).any? { |action| action.includes?(" pull") }
      .must_equal(false)
  end

  # Same check-mode gate on absent(): the rmi never runs, but the removal is
  # still reported exactly like a real one (live-verified against 2.21.6 +
  # containers.podman 1.17.0: changed true, "image": {"state": "Deleted"}).
  it "reports a would-be removal without removing under check mode", tags: :docker do
    skip_unless_live_docker
    skip "podman not available" unless podman_available?
    skip "alpine image not present locally" unless tag_alpine("docker.io/library/krikri-pi-check2:1")
    begin
      result = PluginSpecHelper.run("podman_image", {
        "name"                => "docker.io/library/krikri-pi-check2",
        "tag"                 => "1",
        "state"               => "absent",
        "_ansible_check_mode" => "True",
      })
      result["failed"].as_bool.must_equal(false)
      result["changed"].as_bool.must_equal(true)
      result["actions"].as_a.map(&.as_s).must_equal(["Removed image docker.io/library/krikri-pi-check2"])
      result["image"].as_h["state"].as_s.must_equal("Deleted")
      result["podman_actions"].as_a.map(&.as_s).any? { |action| action.includes?(" rmi") }
        .must_equal(false)
      Process.run("podman", ["image", "exists", "docker.io/library/krikri-pi-check2:1"],
        output: Process::Redirect::Close, error: Process::Redirect::Close).success?
        .must_equal(true)
    ensure
      Process.run("podman", ["rmi", "-f", "docker.io/library/krikri-pi-check2:1"],
        output: Process::Redirect::Close, error: Process::Redirect::Close)
    end
  end
end
