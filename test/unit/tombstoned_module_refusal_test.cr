require "../minitest_helper"
require "../../src/krikri/playbook_parser"

# The parse-time tombstone refusal for collection-removed modules and
# action plugins. Real (probed by the orchestrator against
# ansible-core 2.19.11 - do not re-derive) refuses the WHOLE playbook
# at load time for a task using a module the collection's
# meta/runtime.yml plugin_routing.<leaf>.tombstone marks removed:
# rc=1 (NOT the generic couldn't-resolve rc=4), zero tasks run (not
# even `Gathering Facts`), even when the offending task sits behind
# `when: false`, with "[ERROR]: <message>" plus the task's Origin
# block on stderr. The check consults the RESOLVED name ahead of
# trusting krikri's own native-resolution result, so a tombstoned FQCN
# krikri also implements natively (community.crypto.openssl_certificate
# -> MODULE_ALIASES -> x509_certificate) refuses the load too.
#
# The message table is REMOVED_MODULE_TOMBSTONES
# (src/krikri/module_registry.cr), extended from the orchestrator's
# collection-reference data (.tombstones_ref.json): every entry there
# is type =="modules" (the data set has zero type =="action" entries;
# the one action-plugin tombstone real refuses at load is
# ansible.builtin.include, refused upstream of the table).

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook_binary(pb : String, env : Hash(String, String)? = nil) : {Process::Status, String, String}
  playbook = File.tempname("tombstone-refusal", ".yml")
  File.write(playbook, pb)
  out_io = IO::Memory.new
  err_io = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: out_io, error: err_io, env: env)
  {status, out_io.to_s, err_io.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

# A tmp role calling bare `consul_acl:` with NO library/ source - the
# negative half of the library/-shadows-tombstone test.
private def parse_bare_consul_acl_role : Krikri::Playbook
  root = PluginSpecHelper.tmp_path("tombstone-library-shadow-bare")
  FileUtils.mkdir_p(File.join(root, "roles", "consulrole", "tasks"))
  File.write(File.join(root, "roles", "consulrole", "tasks", "main.yml"), <<-YAML
    - name: bare consul_acl with no library source
      consul_acl:
        state: present
    YAML
  )
  play_yaml = <<-YAML
    - hosts: all
      roles:
        - consulrole
    YAML
  Krikri::PlaybookParser.parse_string(play_yaml, File.join(root, "site.yml"))
end

describe "parse-time tombstone refusal for collection-removed modules" do
  it "raises RemovedModuleError with community.windows.win_domain_user's exact removal message" do
    # community.windows 3.0.0 tombstoned the module in favor of
    # microsoft.ad.user - ansible-playbook refuses the whole playbook
    # at load (probed real 2.19.11: rc=1, zero tasks run, even behind
    # a false when:).
    assert_raises_message(Krikri::RemovedModuleError,
      "The 'community.windows.win_domain_user' module has been removed. " \
      "Use microsoft.ad.user instead. This feature was removed from " \
      "collection 'community.windows' version 3.0.0.") do
      Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: removed module
              community.windows.win_domain_user:
                name: x
        YAML
      )
    end
  end

  it "raises RemovedModuleError for a natively-implemented FQCN ahead of native resolution (community.crypto.openssl_certificate)" do
    # The tombstone check must fire BEFORE krikri's own native/alias
    # resolution: MODULE_ALIASES maps community.crypto.openssl_certificate
    # onto the existing x509_certificate plugin binary, and real's
    # loader instead resolves the name and then consults the
    # collection's runtime.yml tombstone - so the load aborts (probed
    # real 2.19.11: rc=1, zero tasks, even behind when: false), it does
    # not run the implemented module. The check used to live inside the
    # `unless resolved` branch of parse_task, where this spelling
    # resolved and never reached it.
    assert_raises_message(Krikri::RemovedModuleError,
      "The 'community.crypto.openssl_certificate' module has been removed. " \
      "The 'community.crypto.openssl_certificate' module has been renamed " \
      "to 'community.crypto.x509_certificate'. This feature was removed " \
      "from collection 'community.crypto' version 2.0.0.") do
      Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: removed despite native implementation
              community.crypto.openssl_certificate:
                path: /tmp/cert.pem
              when: false
        YAML
      )
    end
  end

  it "still resolves the builtin-runtime spellings of openssl_certificate onto x509_certificate" do
    # The inverse guard: only the community.crypto FQCN spelling is
    # tombstoned by community.crypto itself. The bare,
    # ansible.builtin.- and ansible.legacy.-qualified spellings resolve
    # through ansible_builtin_runtime.yml's redirect onto
    # community.crypto.x509_certificate, which no tombstone kills - a
    # role like weareinteractive.openssl writing the bare form must
    # keep running the implemented module.
    bare = Krikri::PlaybookParser.parse_string(<<-YAML
      - hosts: all
        tasks:
          - name: builtin redirect spelling
            openssl_certificate:
              path: /tmp/cert.pem
      YAML
    )
    bare.plays[0].tasks[0].module_name.must_equal("community.crypto.x509_certificate")
  end

  it "keeps the community.docker.docker_compose tombstone message byte-identical" do
    # The one pre-existing custom-message tombstone entry: keep its
    # value exactly as it was through the table's collection-wide
    # extension.
    Krikri::PlaybookParser::REMOVED_MODULE_TOMBSTONES["community.docker.docker_compose"].must_equal(
      Krikri::PlaybookParser::DOCKER_COMPOSE_REMOVAL_MESSAGE)
  end

  it "refuses community.general.webfaction_app with its own removal message" do
    # A different warning_text shape from the reference data - the
    # table entries carry each collection's own byte-identical removal
    # text, not a re-composed one.
    assert_raises_message(Krikri::RemovedModuleError,
      "The 'community.general.webfaction_app' module has been removed. " \
      "This module relied on HTTPS APIs that do not exist anymore and " \
      "there is no clear path to update. This feature was removed from " \
      "collection 'community.general' version 9.0.0.") do
      Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: removed module
              community.general.webfaction_app:
                name: x
        YAML
      )
    end
  end

  it "refuses the removed include: action plugin with its load-time removal message (RemovedActionError)" do
    # The one action-plugin tombstone real refuses at playbook load
    # (ansible.builtin.include, removed from ansible-core after
    # 2023-05-16) - the failure even when the include's file is
    # perfectly valid, and the reference data has no other
    # type =="action" entries.
    assert_raises_message(Krikri::RemovedActionError,
      "The 'ansible.builtin.include' action plugin has been removed. " \
      "Use include_tasks or import_tasks instead. This feature was " \
      "removed from ansible-core in a release after 2023-05-16.") do
      Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: removed include action
              ansible.builtin.include: other.yml
        YAML
      )
    end
  end

  it "keeps the generic couldn't-resolve UnresolvedModuleError path for a NON-tombstoned removed name" do
    # ec2_remote_facts has no custom concern here: it is
    # REMOVED_MODULE_TOMBSTONED with nil (generic wording), and even a
    # name like kubernetes.core.helm_repository (tombstoned nowhere,
    # krikri simply hasn't ported it) must NOT take the RemovedModuleError
    # rc=1 path - the graceful unavailable_module flow it keeps.
    assert_raises_message(Krikri::UnresolvedModuleError,
      "couldn't resolve module/action 'ec2_remote_facts'. " \
      "This often indicates a misspelling, missing collection, or incorrect module path.") do
      Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: generic refusal
              ec2_remote_facts:
        YAML
      )
    end
    # The helm_repository half is NOT controller-state-dependent: krikri
    # never refuses a playbook over a name its own tables cannot resolve
    # (that refusal was never approved and made the whole run depend on
    # what the controller had installed), so the name always parses into
    # the graceful unavailable_module flow - whatever
    # ANSIBLE_COLLECTIONS_PATH says - and never takes the
    # RemovedModuleError rc=1 path.
    parsed = Krikri::PlaybookParser.parse_string(<<-YAML
      - hosts: all
        tasks:
          - name: unimplemented, unresolved - graceful, not refused
            kubernetes.core.helm_repository:
              repo_name: foo
      YAML
    )
    parsed.plays[0].tasks[0].unavailable_module.must_equal("kubernetes.core.helm_repository")
  end

  it "lets a role's own library/consul_acl.py shadow the collection tombstone for bare consul_acl (issue #724)" do
    # ansible's observed behaviour (eagleusb.consul_acl): the loader
    # resolves a BARE module name against the role's / playbook's own
    # `library/<name>` sources BEFORE any collection lookup, so such a
    # file shadows community.general's tombstone entirely - the role's
    # earlier assert task fails the run instead, and nothing is refused
    # at parse. A bare name with no library/ source is still refused.
    root = PluginSpecHelper.tmp_path("tombstone-library-shadow")
    library_dir = File.join(root, "roles", "consulrole", "library")
    FileUtils.mkdir_p(library_dir)
    File.write(File.join(library_dir, "consul_acl.py"), "# fixture\n")
    FileUtils.mkdir_p(File.join(root, "roles", "consulrole", "tasks"))
    File.write(File.join(root, "roles", "consulrole", "tasks", "main.yml"), <<-YAML
      - name: bare consul_acl served from the role's own library
        consul_acl:
          state: present
      YAML
    )
    play_yaml = <<-YAML
      - hosts: all
        roles:
          - consulrole
      YAML
    parsed = Krikri::PlaybookParser.parse_string(play_yaml, File.join(root, "site.yml"))
    # The name flows through unresolved (the executor's module search
    # finds the library/ source and runs it), keeping the as-written
    # spelling.
    parsed.plays[0].tasks[0].module_name.must_equal("consul_acl")
    # Drop the role dir before the negative half: loading a role
    # registers its library/ root in PythonFilterRunner's process-global
    # registry, which would make the no-library case below "find" this
    # file and skip its expected refusal.
    FileUtils.rm_rf(root)

    # The no-library half is fixed by krikri's OWN tables, like the
    # redirect-hop refusals below: the builtin runtime redirects bare
    # `consul_acl` onto community.general.consul_acl, krikri knows that
    # collection, so the chain dies in its tombstone (RemovedModuleError
    # rc=1) - identically whether or not this controller has
    # community.general installed. Only a real library/ source may escape
    # it.
    assert_raises_message(Krikri::RemovedModuleError,
      "The 'community.general.consul_acl' module has been removed. " \
      "Use community.general.consul_token and/or community.general.consul_policy instead. " \
      "This feature was removed from collection 'community.general' version 10.0.0.") do
      parse_bare_consul_acl_role
    end
  end
end

describe "parse-time tombstone refusal end to end (krikri-playbook binary)" do
  it "rc=1 with the [ERROR] + Origin block on stderr and zero tasks run for community.windows.win_domain_user" do
    # Whole-playbook-load refusal shape (probed real 2.19.11): not even
    # `Gathering Facts` runs, PLAY RECAP never prints, stderr carries
    # the message plus the task's Origin block.
    status, stdout, stderr = run_playbook_binary(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: removed module
            community.windows.win_domain_user:
              name: x
          - name: would-be-next
            ansible.builtin.debug: msg=hi
      YAML
    status.exit_code.must_equal(1, "stdout:\n#{stdout}\nstderr:\n#{stderr}")
    stderr.must_include("[ERROR]: The 'community.windows.win_domain_user' module has been removed. Use microsoft.ad.user instead. This feature was removed from collection 'community.windows' version 3.0.0.")
    stderr.must_include("Origin: ")
    stderr.must_include("tombstone-refusal")
    stderr.must_include("^ column ")
    stdout.wont_include("Gathering Facts")
    stdout.wont_include("TASK [")
    stdout.wont_include("PLAY RECAP")
  end

  it "rc=1 even behind `when: false` for the natively-implemented community.crypto.openssl_certificate FQCN" do
    status, stdout, stderr = run_playbook_binary(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: native-defeating tombstone
            community.crypto.openssl_certificate:
              path: /tmp/cert.pem
            when: false
      YAML
    status.exit_code.must_equal(1, "stdout:\n#{stdout}\nstderr:\n#{stderr}")
    stderr.must_include("The 'community.crypto.openssl_certificate' module has been removed.")
    stdout.wont_include("TASK [")
    stdout.wont_include("PLAY RECAP")
  end

  it "keeps the generic rc=4 end-of-run path for a genuinely-reached, non-tombstoned unimplemented module" do
    # The non-tombstoned unimplemented name must NOT take the tombstone
    # rc=1 path: run to a PLAY RECAP, then exit 4 via the runtime
    # reachable_unavailable_modules machinery (helm_repository is not
    # tombstoned anywhere - krikri simply hasn't ported it). The lazy
    # path needs the controller to RESOLVE the name, so the spawned
    # binary gets a fixture tree (child env only) whose kubernetes.core
    # ships the module file - identical on any controller.
    fixture_root = PluginSpecHelper.tmp_path("tombstone-refusal-collections")
    module_dir = File.join(fixture_root, "ansible_collections", "kubernetes", "core", "plugins", "modules")
    FileUtils.mkdir_p(module_dir)
    File.write(File.join(module_dir, "helm_repository.py"), "#!/usr/bin/python\n")
    status, stdout, _stderr = run_playbook_binary(<<-YAML, {"ANSIBLE_COLLECTIONS_PATH" => fixture_root})
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: unimplemented, genuinely reached
            kubernetes.core.helm_repository:
              repo_name: foo
          - name: still runs
            ansible.builtin.debug: msg=hi
      YAML
    status.exit_code.must_equal(4, "stdout:\n#{stdout}")
    stdout.must_include("PLAY RECAP")
    stdout.must_include("TASK [still runs]")
    _stderr.wont_include("module has been removed")
  end
end

describe "redirect-target and builtin-runtime tombstone refusals (issue #8)" do
  # The bare-spelling redirect hop is keyed on krikri's OWN knowledge of
  # the target collection (known_collection?, baked from the captured
  # environment), not on what this controller has installed - so the
  # assertion is the same everywhere.
  it "refuses bare docker_service with community.general.docker_service's removal message" do
    assert_raises_message(Krikri::RemovedModuleError,
      "The 'community.general.docker_service' module has been removed. " \
      "Use community.docker.docker_compose instead. This feature was " \
      "removed from collection 'community.general' version 2.0.0.") do
      Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: removed via redirect
              docker_service:
                project_name: x
        YAML
      )
    end
  end

  it "refuses the ansible.builtin./ansible.legacy. spellings of docker_service the same way" do
    # Real resolves both qualified spellings through the same
    # builtin-runtime redirect and refuses with the RESOLVED FQCN's
    # message (live-verified vs 2.19.11: neither spelling echoes
    # ansible.builtin./ansible.legacy. in the message).
    Krikri::CollectionIndex.known_collection?("community.general").must_equal(true)
    ["ansible.builtin.docker_service", "ansible.legacy.docker_service"].each do |spelling|
      assert_raises_message(Krikri::RemovedModuleError,
        "The 'community.general.docker_service' module has been removed. " \
        "Use community.docker.docker_compose instead. This feature was " \
        "removed from collection 'community.general' version 2.0.0.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: qualified spelling
                #{spelling}:
                  project_name: x
          YAML
        )
      end
    end
  end

  it "refuses bare docker_image_facts through the redirect hop with its FQCN's message" do
    # A bare name NOT in the tombstone table under its own spelling,
    # whose builtin-runtime redirect still lands on a tombstoned FQCN -
    # the redirect hop is keyed on the redirect TARGET, not on the
    # as-written spelling (live-verified vs 2.19.11: bare
    # `docker_image_facts:` -> community.general.docker_image_facts,
    # rc=1).
    Krikri::CollectionIndex.known_collection?("community.general").must_equal(true)
    assert_raises_message(Krikri::RemovedModuleError,
      "The 'community.general.docker_image_facts' module has been removed. " \
      "Use community.docker.docker_image_info instead. This feature was " \
      "removed from collection 'community.general' version 2.0.0.") do
      Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: removed facts module
              docker_image_facts:
        YAML
      )
    end
  end

  it "refuses the ansible-core builtin-runtime module tombstones with the loader's exact message" do
    # The three pre-collection F5 module tombstones in
    # ansible_builtin_runtime.yml's plugin_routing.modules (removal_date
    # 2019-11-06) - refused unconditionally on every controller, since
    # the tombstone lives in ansible.builtin's own routing data
    # (live-verified vs 2.19.11: rc=1, and every spelling's message
    # names the ansible.builtin FQCN).
    {
      "bigip_asm_policy" => "The 'ansible.builtin.bigip_asm_policy' module has been removed. " \
                            "bigip_asm_policy has been removed please use bigip_asm_policy_manage instead. " \
                            "This feature was removed from ansible-core in a release after 2019-11-06.",
      "bigip_facts" => "The 'ansible.builtin.bigip_facts' module has been removed. " \
                       "bigip_facts has been removed please use bigip_device_info module. " \
                       "This feature was removed from ansible-core in a release after 2019-11-06.",
      "bigip_gtm_facts" => "The 'ansible.builtin.bigip_gtm_facts' module has been removed. " \
                           "bigip_gtm_facts has been removed please use bigip_device_info module. " \
                           "This feature was removed from ansible-core in a release after 2019-11-06.",
    }.each do |name, message|
      assert_raises_message(Krikri::RemovedModuleError, message) do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: builtin tombstone
                #{name}:
          YAML
        )
      end
    end
  end

  it "refuses the qualified spellings of bigip_facts with the same ansible.builtin message" do
    ["ansible.builtin.bigip_facts", "ansible.legacy.bigip_facts"].each do |spelling|
      assert_raises_message(Krikri::RemovedModuleError,
        "The 'ansible.builtin.bigip_facts' module has been removed. " \
        "bigip_facts has been removed please use bigip_device_info module. " \
        "This feature was removed from ansible-core in a release after 2019-11-06.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: qualified builtin tombstone
                #{spelling}:
          YAML
        )
      end
    end
  end

  it "refuses the facts alias spellings at load with the generic couldn't-resolve wording (issue #3116)" do
    # facts was setup's alias through ansible-core 2.20 and 2.21 removed
    # it with no redirect, so 2.21.6 refuses the whole playbook at load
    # with the generic wording naming the AS-WRITTEN spelling (probed
    # live vs 2.21.6: all three spellings, rc=4, no PLAY output). The
    # plugins/facts.cr binary keeps serving the engine's own gather path;
    # it is the task NAME that must refuse.
    ["facts", "ansible.builtin.facts", "ansible.legacy.facts"].each do |spelling|
      assert_raises_message(Krikri::UnresolvedModuleError,
        "couldn't resolve module/action '#{spelling}'. " \
        "This often indicates a misspelling, missing collection, or incorrect module path.") do
        Krikri::PlaybookParser.parse_string(<<-YAML
          - hosts: all
            tasks:
              - name: removed facts alias
                #{spelling}:
          YAML
        )
      end
    end
  end

  it "refuses f5_utils at load with the generic wording, not the tombstone removal message" do
    # f5_utils's builtin-runtime entry is plugin_routing.module_utils - not a
    # module tombstone - so no removal message names it, but the name still
    # resolves nowhere (f5networks.f5_modules ships no f5_utils module;
    # live-verified vs 2.21.6, rc=4 zero tasks). Since issue #2895 that is the
    # generic load-time refusal, not the lazy unavailable-module skip.
    error = assert_raises(Krikri::UnresolvedModuleError) do
      Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: module_utils tombstone is not a module tombstone
              f5_utils:
        YAML
      )
    end
    error.is_a?(Krikri::RemovedModuleError).must_equal(false)
    error.message.to_s.must_equal(
      "couldn't resolve module/action 'f5_utils'. " \
      "This often indicates a misspelling, missing collection, or incorrect module path.")
  end

  it "rc=1 with the [ERROR] + Origin block on stderr and zero tasks run for bare docker_service" do
    # The issue #8 end-to-end shape (probed real 2.19.11): rc=1, the
    # community.general.docker_service message naming the RESOLVED FQCN
    # (never the as-written bare spelling), the task's Origin block on
    # stderr, zero tasks run.
    Krikri::CollectionIndex.known_collection?("community.general").must_equal(true)
    status, stdout, stderr = run_playbook_binary(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: removed module
            docker_service:
              project_name: x
          - name: would-be-next
            ansible.builtin.debug: msg=hi
      YAML
    status.exit_code.must_equal(1, "stdout:\n#{stdout}\nstderr:\n#{stderr}")
    stderr.must_include("[ERROR]: The 'community.general.docker_service' module has been removed. Use community.docker.docker_compose instead. This feature was removed from collection 'community.general' version 2.0.0.")
    stderr.must_include("Origin: ")
    stderr.must_include("^ column ")
    stderr.wont_include("couldn't resolve module/action")
    stdout.wont_include("TASK [")
    stdout.wont_include("PLAY RECAP")
  end
end

describe "kubernetes.core.k8s_facts tombstone (issue #847)" do
  # afonsog.k8s_jenkins writes the BARE `k8s_facts:` name: real resolves
  # it through ansible_builtin_runtime.yml's redirect onto
  # kubernetes.core.k8s_facts and then hits that collection's
  # meta/runtime.yml tombstone (2.0.0, use k8s_info) - rc=1 whole-load
  # refusal with the collection's own removal message, not the generic
  # couldn't-resolve rc=4 this engine used to print (live-probed against
  # real with the role's own tasks/main.yml:10 task).
  it "refuses the FQCN spelling with the collection's exact removal message" do
    assert_raises_message(Krikri::RemovedModuleError,
      "The 'kubernetes.core.k8s_facts' module has been removed. " \
      "Use kubernetes.core.k8s_info instead. This feature was removed " \
      "from collection 'kubernetes.core' version 2.0.0.") do
      Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: removed module
              kubernetes.core.k8s_facts:
                api_version: v1
                kind: Namespace
        YAML
      )
    end
  end

  it "refuses the bare spelling through the builtin-runtime redirect hop" do
    # krikri's captured tables carry both hops (the builtin runtime
    # redirect and the collection it lands in), so this answer no longer
    # depends on whether kubernetes.core is installed here.
    assert_raises_message(Krikri::RemovedModuleError,
      "The 'kubernetes.core.k8s_facts' module has been removed. " \
      "Use kubernetes.core.k8s_info instead. This feature was removed " \
      "from collection 'kubernetes.core' version 2.0.0.") do
      Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: removed module, bare spelling
              k8s_facts:
                api_version: v1
                kind: Namespace
        YAML
      )
    end
  end

  it "rc=1 with the [ERROR] + Origin block on stderr and zero tasks run for bare k8s_facts" do
    Krikri::CollectionIndex.known_collection?("kubernetes.core").must_equal(true)
    status, stdout, stderr = run_playbook_binary(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: removed module
            k8s_facts:
              api_version: v1
              kind: Namespace
          - name: would-be-next
            ansible.builtin.debug: msg=hi
      YAML
    status.exit_code.must_equal(1, "stdout:\n#{stdout}\nstderr:\n#{stderr}")
    stderr.must_include("[ERROR]: The 'kubernetes.core.k8s_facts' module has been removed. Use kubernetes.core.k8s_info instead. This feature was removed from collection 'kubernetes.core' version 2.0.0.")
    stderr.must_include("Origin: ")
    stderr.must_include("^ column ")
    stderr.wont_include("couldn't resolve module/action")
    stdout.wont_include("TASK [")
    stdout.wont_include("PLAY RECAP")
  end
end

describe "collection-tombstone block count comment" do
  it "matches the number of keys in the block (issue #3640)" do
    source = File.read(File.join(PROJECT_ROOT, "src", "krikri", "module_registry.cr"))
    if match = source.match(/All (\d+)\s*\n\s*#\s*entries are type "modules"/)
      lines = source[match.end..].lines
      block_end = lines.index { |line| line.strip == "}" } || lines.size
      key_count = lines[0, block_end].count { |line| line.matches?(/^\s*"[^"]+"\s*=>/) }
      key_count.must_equal(match[1].to_i)
    else
      raise "comment count not found"
    end
  end
end

describe "kubernetes.core.k8s_raw tombstone (issue #2112)" do
  # jiri_kremser.spark_operator writes the BARE `k8s_raw:` name, which
  # real resolves through ansible_builtin_runtime.yml's redirect onto
  # kubernetes.core.k8s_raw and then refuses at load on that
  # collection's meta/runtime.yml tombstone (0.1.0) - rc=1, zero tasks
  # run, the collection's own removal message plus the task's Origin.
  it "refuses the FQCN spelling with the collection's exact removal message" do
    assert_raises_message(Krikri::RemovedModuleError,
      "The 'kubernetes.core.k8s_raw' module has been removed. " \
      "The k8s_raw module was slated for deprecation in Ansible 2.10 " \
      "and has been removed. Use kubernetes.core.k8s instead. This " \
      "feature was removed from collection 'kubernetes.core' version " \
      "0.1.0.") do
      Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: removed module
              kubernetes.core.k8s_raw:
                state: present
                src: operator.yaml
        YAML
      )
    end
  end

  it "refuses the bare spelling through the builtin-runtime redirect hop" do
    assert_raises_message(Krikri::RemovedModuleError,
      "The 'kubernetes.core.k8s_raw' module has been removed. " \
      "The k8s_raw module was slated for deprecation in Ansible 2.10 " \
      "and has been removed. Use kubernetes.core.k8s instead. This " \
      "feature was removed from collection 'kubernetes.core' version " \
      "0.1.0.") do
      Krikri::PlaybookParser.parse_string(<<-YAML
        - hosts: all
          tasks:
            - name: removed module, bare spelling
              k8s_raw:
                state: present
                src: operator.yaml
        YAML
      )
    end
  end
end
