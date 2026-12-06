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

  describe ".creds_argument" do
    it "builds user:password creds" do
      Krikri::PluginHelpers::PodmanImage.creds_argument("user", "pass")
        .must_equal(" --creds 'user:pass'")
    end

    it "builds user-only creds" do
      Krikri::PluginHelpers::PodmanImage.creds_argument("user", nil)
        .must_equal(" --creds 'user'")
    end

    it "returns empty when no username" do
      Krikri::PluginHelpers::PodmanImage.creds_argument(nil, "pass").must_equal("")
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
