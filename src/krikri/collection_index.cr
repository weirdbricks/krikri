require "json"
require "set"
require "yaml"
require "./collection_runtime_data"
require "./builtin_module_names_data"
require "./python_filter_runner"
require "./ansible_config"

# krikri's module-name reference data - and nothing else. Every answer here
# comes from krikri's OWN baked tables (collection_runtime_data.cr,
# builtin_module_names_data.cr, captured at dev time by
# scripts/gen_collection_runtime_data.py and scripts/gen_builtin_runtime_data.py),
# the role/playbook `library/` and `action_plugins/` files beside a playbook,
# or its natively ported plugin set. krikri never reads an installed
# ansible-core or collections tree to make a decision: its behavior is
# identical on a controller that has neither installed (see KNOWN_MISSING.md's
# "krikri never consults an installed ansible-core or collections tree").
#
# What is deliberately NOT here: anything about EXECUTING a python plugin.
# A role's or playbook's `library/*.py` module, a collection's python plugin
# and the `ansible.module_utils` imports those executed modules resolve are
# plugin execution, not reference data - they still come from the
# environment (see #roots, PythonModuleRunner).
module Krikri
  module CollectionIndex
    # Maximum redirect chain depth before giving up - no real chain comes
    # close; the cap only stops adversarial cycles.
    private MAX_REDIRECT_HOPS = 12

    # The ansible.* collections whose names resolve as part of the builtin
    # surface: ansible-core's runtime data binds them into builtin resolution
    # and the distro ansible packages ship them with it.
    private LEGACY_CORE_COLLECTIONS = Set{"posix", "netcommon", "utils", "windows", "legacy"}

    # ansible-core's own MODULE_IGNORE_EXTS: the extensions its loader's
    # fuzzy module match skips, so an editor backup or a README beside a
    # module never counts as the module. Duplicated from
    # PythonModuleRunner's (which requires this file) over a generated
    # constants table - keep the two in step.
    MODULE_IGNORE_EXTS = %w[.pyc .pyo .swp .bak ~ .rpm .md .txt .rst .yaml .yml .ini]

    # What krikri's baked tables can say about a module name: true
    # (resolves), false (definitely unresolvable) or nil (undecidable - a
    # collection the capture kept no file tree for, a templated name).
    alias Resolution = {resolves: Bool?}

    # The names in the two probed-absent sets below are GENERATED, not
    # hand-maintained here (issue #3408): scripts/gen_collection_runtime_data.py
    # records the per-collection probe lists, re-validates each name against
    # the pinned first copy on every capture (so a refresh shipping a probed
    # name fails the generator instead of silently keeping a definitive
    # miss), and bakes the lists into CollectionRuntimeData as
    # captured_absent_modules / pinned_absent_names under its --check gate.
    # The prose that used to sit beside the literals lives with the probes
    # in the generator; what a name in each set MEANS is unchanged:
    #
    # captured_absent_modules - module FQCNs the pinned capture release
    # provably ships no module file for, consulted only where a collection's
    # baked file tree cannot show absence itself (openstack.cloud 2.4.1's
    # ten legacy os_* targets, issue #1986; amazon.aws's ec2, kept so the
    # bare and FQCN spellings answer alike though its tree IS captured).
    #
    # pinned_absent_names - names the pinned release ships NEITHER half of
    # (no module file AND no action plugin), consulted ahead of everything
    # else including the legacy-core shortcut (ansible.netcommon.cli_parse
    # in 8.1.0, issue #2497).
    private def self.captured_release_absent_modules : Set(String)
      CollectionRuntimeData.captured_absent_modules
    end

    private def self.pinned_release_absent_names : Set(String)
      CollectionRuntimeData.pinned_absent_names
    end

    # Collection roots: directories that CONTAIN an `ansible_collections/`
    # tree, in real's own search order. Kept ONLY for python plugin
    # execution: an executed module's `from ansible_collections.ns.coll...`
    # and `ansible.module_utils` imports are resolved from these (see
    # PythonModuleRunner#collection_search_roots). No name-resolution,
    # version or deprecation answer reads them.
    @@roots : Array(String)? = nil
    @@role_meta_collections = Hash(String, Array(String)).new

    # Test seam: forget the per-role memo and collection roots (a spec can
    # point at a scratch role or env and re-read them). The decoded baked
    # tables are constant data and need no reset.
    def self.reset! : Nil
      @@role_meta_collections.clear
      @@roots = nil
    end

    def self.roots : Array(String)
      cached = @@roots
      return cached if cached

      # COLLECTIONS_PATHS exactly as ansible-core computes it: the
      # ANSIBLE_COLLECTIONS_PATH entries REPLACE the two default install
      # locations (issue #2010), they are not searched ahead of them.
      roots = AnsibleConfig.collections_paths

      # The python package directories, where a distro/pip ansible-core
      # install keeps its shipped ansible_collections tree. Only an
      # already-installed `ansible_collections` subtree is a root; the
      # python interpreter that `python3 -c "import sysconfig"` names is
      # covered by the glob below.
      bases = AnsibleConfig.collections_scan_sys_path? ? package_bases : [] of String
      bases.each do |base|
        candidate = File.join(base, "ansible_collections")
        roots << candidate if Dir.exists?(candidate)
      end

      roots = roots.uniq!
      @@roots = roots
      roots
    end

    # Base directories that may contain an `ansible/` package. Globbed
    # rather than hardcoded so point releases (/usr/lib/python3.11 vs
    # python3.12) both match.
    #
    # The order mirrors the controller python's own sys.path, because real's
    # collection finder searches the configured COLLECTIONS_PATHS entries and
    # then appends sys.path (AnsibleCollectionFinder's scan_sys_paths), so a
    # collection installed in TWO trees resolves from the user site-packages
    # copy first - a `pip install --user` upgrade shadows the distro
    # package, exactly like any other python import. Emitting the system
    # trees first made krikri load a plugin file from an older distro
    # collection while real loaded the user-site one, and the two releases'
    # differing deprecated module_utils imports then diverged the
    # deprecation-warning trailer (issue #3548: kubernetes.core 6.1.0's
    # lookup/k8s.py still imports `ansible.module_utils.common.
    # _collections_compat`, 6.6.0 does not, so krikri printed the shim's
    # [DEPRECATION WARNING] block against a controller whose real run was
    # silent).
    private def self.package_bases : Array(String)
      bases = [] of String
      if home = ENV["HOME"]?
        Dir.glob("#{home}/.local/lib/python3*/site-packages").each do |candidate|
          bases << candidate if Dir.exists?(candidate)
        end
      end
      ["/usr/local/lib", "/usr/lib", "/opt"].each do |prefix|
        Dir.glob("#{prefix}/python3*").each do |pydir|
          ["dist-packages", "site-packages"].each do |leaf|
            candidate = File.join(pydir, leaf)
            bases << candidate if Dir.exists?(candidate)
          end
        end
      end
      bases.uniq!
    rescue
      # Dir.glob raises when the process's own working directory vanished
      # (a plugin's `chdir:` case) - no roots is the honest answer.
      [] of String
    end

    # Is "ns.coll" a collection krikri's captured environment could see?
    # Stays true for collections krikri only keeps routing/version data on
    # (there are 90+ of them) - a name inside one resolves or not per that
    # data, never per what this controller has installed.
    def self.known_collection?(namespace : String, collection : String) : Bool
      CollectionRuntimeData.known_collections.includes?("#{namespace}.#{collection}")
    end

    def self.known_collection?(fq : String) : Bool
      CollectionRuntimeData.known_collections.includes?(fq)
    end

    # The release version of a collection ("ns.coll"): the playbook-adjacent
    # tree's own MANIFEST.json when the play ships one, else the captured
    # release - nil when the capture saw no MANIFEST.json for it (a raw git
    # checkout carries galaxy.yml instead) or never saw the collection at all.
    def self.collection_version(fq : String, playbook_dir : String? = nil) : String?
      if adjacent = playbook_collection_version(fq, playbook_dir)
        return adjacent
      end
      CollectionRuntimeData.collection(fq).try(&.version)
    end

    # The release a playbook-adjacent collection tree declares, or nil when
    # the play does not ship that collection. Real's loader searches
    # `<playbook_dir>/collections/ansible_collections` ahead of every
    # installed or pinned copy (a round hard-links a role's declared
    # collections beside site.yml), so release-gated output follows the tree
    # that travels with the playbook instead of the controller's copies.
    private def self.playbook_collection_version(fq : String, playbook_dir : String?) : String?
      return nil if playbook_dir.nil? || playbook_dir.empty?
      parts = fq.split('.')
      return nil unless parts.size == 2
      manifest = File.join(playbook_dir, "collections", "ansible_collections", parts[0], parts[1], "MANIFEST.json")
      return nil unless File.file?(manifest)
      parsed = JSON.parse(File.read(manifest))
      version = parsed["collection_info"]?.try(&.["version"]?).try(&.as_s?)
      version && !version.empty? ? version : nil
    rescue
      # Unreadable/malformed adjacent manifest: nil, so the baked release
      # (or the caller's fallback) applies, exactly as without the tree.
      nil
    end

    # The version of the collection release whose module source `name`
    # resolves to, following the same redirect chain real's loader walks
    # (bare `mount:` -> ansible.posix.mount through the builtin runtime
    # table, the FQCN spellings straight through): a playbook-adjacent tree's
    # release when it ships the collection, else the captured environment's
    # pin. nil when the name resolves to ansible-core itself, to a
    # role-private library/ module, or when the captured release carries no
    # version - callers keep their existing modeling then.
    def self.module_provider_version(name : String, playbook_dir : String? = nil) : String?
      if pinned = CollectionRuntimeData.module_versions[name]?
        if adjacent = playbook_collection_version(pinned[0], playbook_dir)
          return adjacent
        end
        return pinned[1].empty? ? nil : pinned[1]
      end
      module_provider_collection(name).try { |collection_fq| collection_version(collection_fq, playbook_dir) }
    end

    # The collection whose module source `name` resolves to (its FQCN
    # `namespace.collection`), following the same redirect chain real's
    # loader walks. nil when the name resolves to ansible-core itself or to
    # a role-private library/ module.
    def self.module_provider_collection(name : String) : String?
      return nil if name.empty? || name.includes?("{{")
      if pinned = CollectionRuntimeData.module_versions[name]?
        return pinned[0]
      end
      resolved = module_redirect_chain(name)
      parts = resolved.split('.')
      if parts.size >= 3
        return nil if builtin_core_namespace?(parts[0], parts[1])
        return "#{parts[0]}.#{parts[1]}"
      end
      # A bare name with no redirect entry is matched against every
      # captured collection's plugins/modules/ in FQCN order (real's loader
      # scans each of them; the captured data is sorted so the answer does
      # not depend on directory-listing order).
      CollectionRuntimeData.collections.each do |collection_fq, entry|
        paths = entry.paths || next
        return collection_fq if paths.includes?("plugins/modules/#{resolved}.py")
      end
      nil
    end

    # Whether `version` (a collection release's MANIFEST.json `version`)
    # predates major.minor.patch, comparing the numeric leading segments.
    # An unknown/unparseable version counts as predating: the callers model
    # the OLDER module line when they cannot pin the resolved release
    # (ansible-core's own modules, role-private library/ sources, releases
    # without a MANIFEST.json) - the same conservative default the engine
    # hardcoded before the resolved release became visible.
    def self.version_before?(version : String?, major : Int32, minor : Int32, patch : Int32 = 0) : Bool
      return true unless version
      numbers = version.split('.').map { |segment| segment.to_i? || 0 }
      got_major = numbers[0]? || 0
      got_minor = numbers[1]? || 0
      got_patch = numbers[2]? || 0
      return got_major < major if got_major != major
      return got_minor < minor if got_minor != minor
      got_patch < patch
    end

    # Is the bare *name* one of ansible-core's own lookup plugins?
    def self.builtin_lookup?(name : String) : Bool
      builtin_lookup_names.includes?(name)
    end

    # Could real's plugin loader resolve a BARE lookup plugin name
    # (`query('dig', ...)`)? Bare lookup (and filter) names resolve through
    # ansible.builtin's own lookups plus the builtin runtime's
    # plugin_routing.lookup redirect table (`redis` -> community.general) -
    # both baked, so the answer is the same on a controller with no
    # collections installed at all (issue #1508).
    #
    # The loader does NOT scan every collection's plugins/lookup for a bare
    # name (bare `dig`/`onepassword` resolve through their redirects, while
    # bare `random_string`/`random_pet`/`merge_variables` fail), so the
    # captured collections' lookup names are deliberately not consulted
    # here - issues #2762/#2763. A redirect target in a tree-less captured
    # collection is settled through the captured lookup inventory
    # (`CollectionRuntimeData.lookup_providers`), which is the lookup twin
    # of the #3407 action-chain fix; nil means the capture could not decide
    # (an empty captured tree, a redirect cycle) and callers must stay
    # permissive.
    def self.bare_lookup_resolves?(name : String) : Bool?
      return nil if name.empty? || name.includes?(".")
      return true if builtin_lookup_names.includes?(name)
      if target = baked_redirects("lookup")[name]?
        return lookup_chain_resolves?(target, Set(String).new)
      end
      false
    end

    # The collection FQCN real's lookup loader loads *name* from: a bare
    # name resolves only through ansible_builtin_runtime.yml's lookup
    # redirect table (`dig` -> `community.general.dig`; issue #3553), an
    # FQCN is used as written, and either spelling follows the provider
    # collection's own plugin_routing.lookup redirects. nil when no
    # collection can own the name (ansible.builtin/legacy lookups live in
    # ansible-core itself, and a bare name with no redirect is not found).
    def self.lookup_plugin_fqcn(name : String) : String?
      return nil if name.empty?
      parts = name.split('.')
      current : String? = nil
      if parts.size == 1
        current = baked_redirects("lookup")[name]?
      elsif parts.size >= 3
        current = name
      end
      return nil unless current

      seen = Set{current}
      while seen.size <= MAX_REDIRECT_HOPS
        current_parts = current.split('.')
        return nil if current_parts.any?(&.empty?)
        return nil if current_parts.size < 3 || builtin_core_namespace?(current_parts[0], current_parts[1])
        leaf = current_parts[2..].join('.')
        collection = CollectionRuntimeData.collection("#{current_parts[0]}.#{current_parts[1]}")
        target = collection.try(&.redirects["lookup"]?.try(&.[leaf]?))
        break unless target
        break if seen.includes?(target)
        seen << target
        current = target
      end
      current
    end

    # The removal message of the lookup tombstone *name* resolves to, or
    # nil when it resolves to no removed plugin. A bare name takes the
    # builtin runtime's lookup redirect first, then each target
    # collection's own plugin_routing.lookup tombstones (issue #3554:
    # `openshift` lands on kubernetes.core's removed-plugin entry).
    def self.lookup_removal_message(name : String) : String?
      return nil if name.empty? || name.includes?("{{")
      fqcn = lookup_plugin_fqcn(name) || return nil
      parts = fqcn.split('.')
      return nil if parts.size < 3 || builtin_core_namespace?(parts[0], parts[1])
      leaf = parts[2..].join('.')
      record = CollectionRuntimeData.collection("#{parts[0]}.#{parts[1]}") || return nil
      record.lookup_tombstones[leaf]?.try { |tombstone| tombstone[:message] }
    end

    # Follows a lookup routing target through collection redirect tables
    # (the captured environment's own plugin_routing.lookup chains): does
    # the chain land on a lookup plugin file? nil when the capture cannot
    # decide (a redirect cycle, an empty captured file tree), matching the
    # #3407 action-chain contract.
    #
    # A tree-less captured collection (routing/version data only) settles
    # through the captured lookup inventory (CollectionRuntimeData.
    # lookup_providers, which covers every captured collection's
    # plugins/lookup files and redirect-resolved names), its own lookup
    # redirects, and its tombstones - the same shape #3407 gave the action
    # chain (issue #3554: bare `k8s`, `conjur_variable`, `grafana_dashboard`,
    # `mongodb` and `laps_password` redirect into tree-less collections whose
    # lookup files real's installed release ships). A tombstone entry is a
    # found-but-removed plugin, so it resolves here; callers that need the
    # removal message ask lookup_removal_message. A redirect into a
    # collection release that ships no plugin (and has no tombstone) stays a
    # definite miss, never undecidable.
    private def self.lookup_chain_resolves?(fqcn : String, seen : Set(String)) : Bool?
      return nil if seen.includes?(fqcn) || seen.size > MAX_REDIRECT_HOPS
      seen << fqcn
      parts = fqcn.split('.')
      return nil if parts.size < 3
      leaf = parts[2..].join('.')
      if parts[0] == "ansible" && parts[1] == "builtin"
        return builtin_lookup_names.includes?(leaf)
      end
      lookup_collection_chain_resolves?("#{parts[0]}.#{parts[1]}", leaf, seen)
    end

    # One collection hop of #lookup_chain_resolves?: its tombstone and own
    # lookup redirect first (real's loader consults routing metadata before
    # importing a file), then the captured file tree or the lookup inventory
    # for a tree-less collection.
    private def self.lookup_collection_chain_resolves?(fq : String, leaf : String, seen : Set(String)) : Bool?
      record = CollectionRuntimeData.collection(fq)
      return false unless record
      return true if record.lookup_tombstones.has_key?(leaf)
      if target = record.redirects["lookup"]?.try(&.[leaf]?)
        return lookup_chain_resolves?(target, seen)
      end
      if paths = record.paths
        return true if paths.includes?("plugins/lookup/#{leaf}.py")
        return nil if paths.empty?
        return false
      end
      CollectionRuntimeData.lookup_providers.includes?(leaf)
    end

    # The ansible_builtin_runtime.yml redirect tables (bare name or FQCN key
    # -> redirect target), one per routing kind ("modules", "action" and
    # "lookup"). Baked from the pinned ansible-core release - the action
    # table is what makes bare `yum:` resolve (its module is gone from
    # ansible-core but the action routing redirects onto ansible.builtin.dnf,
    # and real runs it, live-verified vs 2.19.11).
    #
    # Decoded once per process: re-decoding the blob on every lookup cost
    # ~130ms of CPU per task.
    @@baked_redirects : {Hash(String, String), Hash(String, String), Hash(String, String)}?
    @@builtin_module_names : Set(String)?
    @@builtin_lookup_names : Set(String)?

    private def self.builtin_module_names : Set(String)
      @@builtin_module_names ||= Krikri.builtin_module_names.to_set
    end

    private def self.builtin_lookup_names : Set(String)
      @@builtin_lookup_names ||= Krikri.builtin_lookup_names.to_set
    end

    private def self.baked_redirects(kind : String) : Hash(String, String)
      # Anything other than "modules"/"action" reads the lookup table.
      modules, action, lookups = (@@baked_redirects ||= Krikri.builtin_runtime_redirects)
      case kind
      when "modules" then modules
      when "action"  then action
      else                lookups
      end
    end

    # A bare module name's ansible_builtin_runtime.yml redirect target
    # ("modules" routing), when the builtin runtime carries one for it (bare
    # `docker_service:` -> community.general.docker_service) - the hop real's
    # loader takes a bare name through before any target collection's own
    # meta/runtime.yml (and its tombstones) is consulted. nil when the name
    # has no builtin-runtime redirect.
    def self.builtin_module_redirect(name : String) : String?
      baked_redirects("modules")[name]?
    end

    # A bare module name's ansible_builtin_runtime.yml ACTION routing
    # redirect target, when the builtin runtime carries one for it (bare
    # `yum:` -> ansible.builtin.dnf is action-only, issue #3124). nil when
    # the name has no builtin-runtime action redirect.
    def self.builtin_action_redirect(name : String) : String?
      baked_redirects("action")[name]?
    end

    # The module name real's loader reports after chasing the FULL redirect
    # chain: ansible_builtin_runtime.yml hops (for a bare name or an
    # ansible.builtin./ansible.legacy. leaf, module routing and then action
    # routing - real resolves the action handler first, and `yum:` only has
    # an action-routing entry) and then every target collection's own
    # plugin_routing redirect from the captured environment, until no entry
    # matches (cycle-limited like real's own chase). A name with no redirect
    # entry comes back unchanged.
    #
    # The name real reports in the task-args finalization error is the chain
    # END, not the first hop (issue #800: 'hetzner.hcloud.ssh_key', not the
    # intermediate FQCN, live-verified vs 2.19.11 for both the bare and the
    # FQCN spelling).
    def self.module_redirect_chain(name : String) : String
      module_redirect_hops(name).last
    end

    # Every name the redirect chase visits, starting with `name` itself and
    # ending at module_redirect_chain(name). Real's loader records a
    # plugin_routing deprecation at whichever hop carries it, not only at the
    # chain end (issue #3638: community.mysql.mysql_db deprecates itself and
    # then redirects on to ansible.mysql.mysql_db).
    def self.module_redirect_hops(name : String) : Array(String)
      hops = [name]
      seen = Set{name}
      while seen.size <= MAX_REDIRECT_HOPS
        target = redirect_target(hops.last) || break
        break if seen.includes?(target)
        seen << target
        hops << target
      end
      hops
    end

    # One hop of the chain for `current`: the redirect entry that matches
    # it, or nil at the chain end (no entry anywhere). Mirrors the split
    # real's loader makes: a bare name and an ansible.builtin./
    # ansible.legacy. leaf hop through ansible_builtin_runtime.yml, a
    # collection FQCN's leaf through the collection's own runtime.yml.
    # Action routing is consulted when module routing has no entry: real's
    # `resolved_fqcn` comes from the action loader, which resolves `yum:` to
    # the dnf action plugin through the action-routing redirect (issue #3124).
    private def self.redirect_target(current : String) : String?
      parts = current.split('.')
      if parts.size == 1
        builtin_module_redirect(current) || builtin_action_redirect(current)
      elsif parts.size >= 2 && builtin_core_namespace?(parts[0], parts[1])
        leaf = parts[2..].join('.')
        return nil if leaf.empty?
        builtin_module_redirect(leaf) || builtin_action_redirect(leaf)
      else
        leaf = parts[2..].join('.')
        return nil if leaf.empty?
        collection = CollectionRuntimeData.collection("#{parts[0]}.#{parts[1]}")
        return nil unless collection
        collection.redirects["modules"]?.try(&.[leaf]?) ||
          collection.redirects["action"]?.try(&.[leaf]?)
      end
    end

    # Is `<leaf>` an ansible-core builtin module? The baked ansible-core
    # name set is the modules/ files plus every ansible_builtin_runtime.yml
    # redirect key - but a redirect key is not a module FILE: real resolves
    # such a bare name through the redirect chain (bare `gc_storage:` ->
    # community.google.gc_storage), so the redirect keys are subtracted
    # again here and those names take the chain instead.
    def self.builtin_module?(leaf : String) : Bool
      builtin_module_names.includes?(leaf) &&
        !baked_redirects("modules").has_key?(leaf) &&
        !baked_redirects("action").has_key?(leaf)
    end

    # Does ansible-core itself ship an action plugin named `<leaf>`?
    def self.builtin_action_plugin?(leaf : String) : Bool
      CollectionRuntimeData.action_plugins.fetch("ansible.builtin", nil).try(&.has_key?(leaf)) || false
    end

    # Whether real's plugin loader finds an ACTION plugin for the task
    # action AS WRITTEN, inside the task's own collections scope - the thing
    # that decides which collection action plugins real IMPORTS (and thus
    # whose deprecated module_utils imports it prints).
    #
    # Real's TaskExecutor._get_action_handler runs
    # `action_loader.has_plugin(action, collection_list=task.collections)`
    # before importing one, and the module LOADER resolves a bare name
    # through ansible-core's own routing (bare `k8s:` redirects to
    # kubernetes.core.k8s with no `collections:` keyword) or the task's
    # listed collections, while the ACTION loader only searches the
    # collections the task scopes. Real therefore
    # runs such a task through `normal` and imports no action plugin, so its
    # `to_bytes`/`to_native`/`to_text` deprecations never print (issue
    # #1352, shonpaz123.dockercoins). A bare name does load one when
    # ansible_builtin_runtime.yml redirects the ACTION routing for it (bare
    # `synchronize:`/`patch:`) or a collection the task's scope lists
    # provides it. nil/unknown scope and one-dot names stay permissive.
    def self.action_plugin_in_scope?(name : String, task_collections : Array(String)? = nil) : Bool
      return true if name.empty? || name.includes?("{{")
      parts = name.split('.')
      return true if parts.size == 2
      if parts.size >= 3
        return true if builtin_core_namespace?(parts[0], parts[1])
        return collection_has_action_plugin?(parts[0], parts[1], parts[2..].join('.')) != false
      end
      return true if builtin_module?(name)
      return true unless task_collections
      if target = baked_redirects("action")[name]?
        result = action_chain_resolves?(target, Set(String).new)
        return result unless result.nil?
      end
      task_collections.any? { |entry| listed_collection_provides?(name, entry) }
    end

    # Would the captured collection `<ns>.<coll>` ship an action plugin (or
    # the module file the generic `normal` action would run) for `leaf`?
    # nil for a collection the capture kept no file tree on - the caller
    # must stay permissive then.
    private def self.collection_has_action_plugin?(namespace : String, collection : String, leaf : String) : Bool?
      paths = CollectionRuntimeData.collection("#{namespace}.#{collection}").try(&.paths)
      return nil unless paths
      return true if action_plugin_events_key?(namespace, collection, leaf)
      paths.includes?("plugins/modules/#{leaf}.py") || paths.includes?("plugins/action/#{leaf}.py")
    end

    private def self.action_plugin_events_key?(namespace : String, collection : String, leaf : String) : Bool
      CollectionRuntimeData.action_plugins.fetch("#{namespace}.#{collection}", nil).try(&.has_key?(leaf)) || false
    end

    private def self.listed_collection_provides?(leaf : String, entry : String) : Bool
      return false unless entry.count('.') == 1
      namespace, collection = entry.split('.', 2)
      # The action plugin inventory covers every captured collection, even
      # the ones with no baked module tree.
      return true if action_plugin_events_key?(namespace, collection, leaf)
      collection_has_action_plugin?(namespace, collection, leaf) == true
    end

    # One hop of an ACTION routing target, nil when undecidable.
    #
    # A collection whose file tree WAS captured settles the hop here: a
    # plugin file (or an action-plugin inventory entry) proves it, and
    # its own plugin_routing.action redirect passes it on. A tree-LESS
    # collection (routing/version data only, 91 of the 102 captured) used
    # to return nil before either could be consulted, so a hop only it
    # could settle stayed undecidable - the module chain settles the
    # same shape (#chain_resolves? follows a tree-less collection's own
    # redirect), and the action chain now does too (issue #3407): the
    # captured action-plugin inventory covers every captured collection
    # even without a file tree, so an inventory hit proves the hop, and
    # the collection's own captured action redirect passes it on -
    # ansible.netcommon's grpc_config -> ansible.netcommon.grpc and
    # community.okd's k8s -> kubernetes.core.k8s_info both land on
    # inventory entries (live-verified vs ansible-core 2.21.6:
    # `ansible.netcommon.grpc_config:` runs grpc's action plugin, failing
    # only on the connection type, and `community.okd.k8s:` runs
    # kubernetes.core's, reporting its deprecation warnings and parameter
    # list). A tree-less hop the inventory and redirects cannot prove
    # stays undecidable: its module files may still ship the leaf
    # (ibm.qradar.rule's action redirect dead-ends at `qradar`, which the
    # inventory lacks, yet real runs the name through the collection's
    # module), never a definite miss - callers gate that on a collection
    # the capture never saw at all (#bare_redirect_resolution).
    private def self.action_chain_resolves?(fqcn : String, seen : Set(String)) : Bool?
      return nil if seen.includes?(fqcn) || seen.size > MAX_REDIRECT_HOPS
      seen << fqcn
      parts = fqcn.split('.')
      return nil if parts.size < 3
      return true if parts[0] == "ansible" && parts[1] == "builtin" && builtin_action_plugin?(parts[2..].join('.'))
      leaf = parts[2..].join('.')
      record = CollectionRuntimeData.collection("#{parts[0]}.#{parts[1]}")
      return nil unless record
      if (paths = record.paths)
        return action_chain_treed_resolves?(fqcn, parts[0], parts[1], leaf, paths, record, seen)
      end
      return true if action_plugin_events_key?(parts[0], parts[1], leaf)
      if target = record.redirects["action"]?.try(&.[leaf]?)
        return action_chain_resolves?(target, seen)
      end
      nil
    end

    # The tree-captured half of #action_chain_resolves?: a plugin file (or
    # an inventory entry) proves the hop, the collection's own action
    # redirect passes it on, and a populated tree that carries neither is
    # a definite miss. An empty captured tree proves nothing (issue
    # #2014): the release real's loader imports ships action plugins the
    # baked tree does not carry (amazon.aws's `aws_s3` -> `s3_object`,
    # issue #3087) - a name probed absent stays a miss, the rest nil.
    private def self.action_chain_treed_resolves?(fqcn : String, namespace : String, collection : String,
                                                  leaf : String, paths : Set(String), record,
                                                  seen : Set(String)) : Bool?
      return true if collection_has_action_plugin?(namespace, collection, leaf)
      if target = record.redirects["action"]?.try(&.[leaf]?)
        return action_chain_resolves?(target, seen)
      end
      return nil if paths.empty? && !captured_release_absent_modules.includes?(fqcn)
      false
    end

    # Whether the PINNED release was probed for `name` and ships neither a
    # module file nor an action plugin for it (see
    # pinned_absent_names). A true answer is real's playbook-load
    # refusal: the parser refuses the whole run rather than letting the name
    # ride the graceful unavailable-module flow.
    def self.pinned_release_ships_nothing?(name : String) : Bool
      pinned_release_absent_names.includes?(name)
    end

    # Whether real's loader resolves `name` to a module file known to the
    # captured environment. Returns false ONLY when krikri's own tables say
    # the name cannot resolve (an ansible-core builtin/redirect miss, or a
    # captured collection that ships no such module file); nil means
    # undecidable (a collection the capture kept no file tree on, a
    # redirect cycle, a templated name) and callers must stay permissive.
    #
    # This is the module-existence check krikri-lint's `syntax-check` rule
    # reports on, and the playbook parser's load-time refusal follows the
    # same verdict: a definite miss refuses the whole playbook at load,
    # while an undecidable or resolvable name takes the executor's
    # unavailable-module flow, so a when:-gated task real would never
    # resolve still skips cleanly here (round 811000). A name in
    # A pinned_absent_names entry is the one exception: it refuses at load
    # wherever real searches (see pinned_release_ships_nothing?).
    def self.reference_resolves?(name : String,
                                 task_collections : Array(String) = [] of String,
                                 role_path : String? = nil,
                                 playbook_dir : String? = nil) : Resolution
      unsure : Resolution = {resolves: nil}
      return unsure if name.empty? || name.includes?("{{")

      parts = name.split('.')
      return fqcn_resolution(name) if parts.size >= 3
      # A one-dot name is not a module FQCN (collections are two
      # components); what real does with one is not worth deciding.
      return unsure if parts.size == 2

      bare_resolution(name, task_collections, role_path, playbook_dir)
    end

    # The FQCN (three-dot-plus) branch. ansible.builtin./ansible.legacy.
    # spellings are decidable against ansible-core's own baked name set: real
    # resolves them inside the builtin package alone (plus the builtin-runtime
    # redirects), never against another collection's files, so a leaf core
    # ships neither half of is a miss it refuses the whole playbook for.
    private def self.fqcn_resolution(name : String) : Resolution
      parts = name.split('.')
      ns, coll = parts[0], parts[1]
      leaf = parts[2..].join('.')
      unsure : Resolution = {resolves: nil}
      return builtin_namespace_resolution(leaf) if builtin_core_namespace?(ns, coll)
      fq = "#{ns}.#{coll}.#{leaf}"
      # A name the pinned release was probed for and ships neither half of
      # settles ahead of everything else - including the legacy-core
      # collections #chain_resolves? resolves unconditionally, which is why
      # the probe set cannot be consulted from inside the chain.
      return {resolves: false} if pinned_release_absent_names.includes?(fq)
      result = chain_resolves?(fq, Set(String).new)
      return {resolves: true} if result[:resolves] == true
      # Module routing undecided: real still consults the action routing
      # before refusing (bare `ios:` resolves only through cisco.ios's
      # action plugin, live-verified vs 2.19.11), and a tree-less
      # collection's action hop settles the name exactly like its module
      # hop does (community.okd.k8s -> kubernetes.core.k8s_info, whose
      # action plugin the inventory carries - issue #3407). A proven
      # action hit resolves; every other action verdict keeps the module
      # chain's: a definite module miss needs its own dead action chain
      # before it reads false, and an undecidable module chain stays
      # undecidable.
      action = action_chain_resolves?(fq, Set(String).new)
      return {resolves: true} if action == true
      return unsure unless result[:resolves] == false
      action.nil? ? unsure : {resolves: action}
    end

    # The `ansible.builtin.<leaf>` / `ansible.legacy.<leaf>` branch: a module
    # or action plugin ansible-core itself ships, else the redirect hop its
    # builtin runtime data takes for a name that moved into a collection
    # (`ansible.builtin.macports:` resolves through community.general's
    # release, live-verified vs 2.21.6). Real's loader searches no other
    # collection for an explicit builtin/legacy spelling, so a leaf neither
    # half covers is a definite miss. A dotted leaf is the FQCR subdir
    # grammar rather than a flat plugin name, and stays undecidable.
    private def self.builtin_namespace_resolution(leaf : String) : Resolution
      return {resolves: nil} if leaf.empty? || leaf.includes?('.')
      return {resolves: true} if builtin_module?(leaf) || builtin_action_plugin?(leaf)

      # The redirect hops are the same tables a bare name takes; a leaf
      # neither half covers is a definite miss.
      decided, _uncertain = bare_redirect_resolution(leaf)
      decided || {resolves: false}
    end

    # The bare-name branch: ansible-core module file, builtin-runtime
    # redirect, the `collections:` keyword's listed collections, then the
    # role/playbook-private library/ roots. Unscoped collections are never
    # consulted: ansible's legacy finder only routes ansible.builtin.*.
    private def self.bare_resolution(name : String,
                                     task_collections : Array(String),
                                     role_path : String?,
                                     playbook_dir : String?) : Resolution
      return {resolves: true} if builtin_module?(name)

      # A library/ source outranks everything collection-side: ansible
      # resolves a bare name against the role's / playbook's own
      # `library/` BEFORE the collection loader, so a redirect chain that
      # dies in a removed module (issue #724: bare `consul_acl:` ->
      # community.general.consul_acl's tombstone) is never consulted when
      # the library file exists.
      return {resolves: true} if library_module?(name, role_path, playbook_dir)

      # A chain the capture could not decide must stay undecidable rather
      # than fall through to "cannot exist anywhere": the capture kept no
      # file tree for that target (issue #1744), and a caller that refuses
      # definitive misses would then abort a run real performs.
      decided, uncertain = bare_redirect_resolution(name)
      return decided if decided

      return {resolves: true} if task_collections.any? { |entry| listed_collection_provides?(name, entry) }

      # Real's legacy finder only tries the ansible.builtin.<name> routing
      # (issue #3131): it never scans unscoped collections for a bare module
      # name, so a leaf another collection ships is a miss real refuses at
      # load unless the task's collections: scope lists it (decided above).

      # A task/play `collections:` list naming a release the capture kept no
      # module tree for is undecidable, not a miss: real searches that
      # collection first and this engine cannot see what it ships.
      return {resolves: nil} if task_collections.any? { |entry| scope_undecidable?(entry) }

      # A role-local action plugin: shipping `action_plugins/<name>.py`
      # inside a role makes the bare action name resolve at load time
      # (issue #517).
      return {resolves: true} if local_action_plugin?(name, role_path, playbook_dir)

      {resolves: uncertain ? nil : false}
    end

    # The builtin-runtime redirect hops a BARE name takes - the module
    # routing first, then the action routing (bare `yum:` -> ansible.builtin.dnf
    # is action-only) - as the decision the chain settles on, or nil when the
    # name has no redirect at all. The flag says a chain the capture could not
    # follow was seen, which keeps the caller's verdict undecidable rather than
    # a false miss.
    #
    # A redirect into a collection the capture never saw AT ALL is a definitive
    # miss, not an undecidable one: real's loader follows the routing entry,
    # fails to import the collection and refuses the whole playbook at load
    # (rc=4, the "[ERROR]: couldn't resolve module/action '<bare spelling>'"
    # line with the task's Origin), even behind a `when: false` (issue #2476:
    # bare `dellos9_config:` -> dellemc.os9's os9_config).
    # A target collection the capture DID see stays undecidable: the collection
    # exists, only its file tree is missing (google.cloud's gcp_compute_disk,
    # issue #1744).
    private def self.bare_redirect_resolution(name : String) : {Resolution?, Bool}
      uncertain = false
      if target = baked_redirects("modules")[name]?
        return { {resolves: false}, false } if redirect_target_collection_unknown?(target)
        result = chain_resolves?(target, Set(String).new)
        return { {resolves: result[:resolves]}, false } unless result[:resolves].nil?
        uncertain = true
      end

      if target = baked_redirects("action")[name]?
        return { {resolves: false}, false } if redirect_target_collection_unknown?(target)
        action = action_chain_resolves?(target, Set(String).new)
        return { {resolves: action}, false } unless action.nil?
        uncertain = true
      end

      {nil, uncertain}
    end

    # Whether a captured collection record carries no usable module file
    # tree - a release whose routing/version data landed but whose plugin
    # files did not (see #chain_resolves?'s empty-tree note). It cannot show
    # a plugin absent, so a scope naming it proves nothing.
    private def self.scope_undecidable?(entry : String) : Bool
      return false unless entry.count('.') == 1
      record = CollectionRuntimeData.collection(entry) || return false
      (paths = record.paths).nil? || paths.empty?
    end

    # Whether the bare-name redirect `target` lands on a collection the
    # captured environment never saw - the case real's loader cannot import at
    # all, so the name is absent everywhere it looks. The collection the
    # capture DID record (even with routing/version data only) is undecidable
    # instead (see #bare_resolution).
    private def self.redirect_target_collection_unknown?(target : String) : Bool
      parts = target.split('.')
      return false if parts.size < 3
      # ansible.builtin/legacy targets are core-provided by definition.
      return false if builtin_core_namespace?(parts[0], parts[1])
      !known_collection?(parts[0], parts[1])
    end

    # Only the builtin/legacy ansible.* namespaces resolve inside ansible-core
    # itself rather than against a collection's own files.
    private def self.builtin_core_namespace?(ns : String, coll : String) : Bool
      ns == "ansible" && (coll == "builtin" || coll == "legacy")
    end

    # Whether the PLAYBOOK-ADJACENT collection tree - the
    # `<playbook_dir>/collections/ansible_collections` real's loader
    # searches, where a round's role dependencies land
    # (krikri-role-tester hard-links them beside site.yml) - ships
    # `<ns>.<coll>`. Deliberately only that tree: it is play INPUT that
    # travels with the playbook, unlike the controller's installed set,
    # which no name-resolution answer reads (see this file's header and
    # KNOWN_MISSING.md's "never consults an installed ansible-core or
    # collections tree").
    def self.playbook_collection?(ns : String, coll : String, playbook_dir : String?) : Bool
      return false if playbook_dir.nil? || playbook_dir.empty?
      File.directory?(File.join(playbook_dir, "collections", "ansible_collections", ns, coll))
    end

    # Would that adjacent tree resolve the redirect target `fqcn`? Only the
    # target collection's own presence is checked: whether that release
    # still ships the leaf is not checked here.
    def self.playbook_collection_provides?(fqcn : String, playbook_dir : String?) : Bool
      parts = fqcn.split('.')
      return false if parts.size < 3
      playbook_collection?(parts[0], parts[1], playbook_dir)
    end

    # Would that adjacent tree answer a BARE module/action name? Real's loader
    # searches it for bare names the same way it searches the collections it
    # has installed, and the tree is play INPUT a round hard-links beside
    # site.yml, so a task name it ships is not a miss.
    def self.playbook_tree_provides_module?(leaf : String, playbook_dir : String?) : Bool
      return false if playbook_dir.nil? || playbook_dir.empty?
      return false if leaf.empty? || leaf.includes?('.')
      root = File.join(playbook_dir, "collections", "ansible_collections")
      return false unless File.directory?(root)
      Dir.glob(File.join(root, "*", "*", "plugins", "{modules,action}", "**", "#{leaf}.py")).present?
    end

    # The redirect-chain resolution for an FQCN, walking the MODULE routing
    # tables (the action and lookup chains have their own walkers).
    private def self.chain_resolves?(fqcn : String, seen : Set(String)) : Resolution # ameba:disable Metrics/CyclomaticComplexity
      return {resolves: nil} if seen.includes?(fqcn) || seen.size > MAX_REDIRECT_HOPS
      seen << fqcn

      parts = fqcn.split('.')
      return {resolves: nil} if parts.size < 3
      ns, coll = parts[0], parts[1]
      leaf = parts[2..].join('.')

      return {resolves: builtin_module?(leaf)} if ns == "ansible" && coll == "builtin"

      record = CollectionRuntimeData.collection("#{ns}.#{coll}")
      if record && (paths = record.paths)
        result = captured_collection_resolution(paths, record.redirects, leaf, fqcn, seen)
        return result unless result[:resolves] == false
        # The names probed against the captured release stay definitive even
        # where the tree cannot show it.
        return {resolves: false} if captured_release_absent_modules.includes?(fqcn)
        # Otherwise an EMPTY captured tree proves nothing: only a populated
        # tree can show a plugin file absent, so an empty one is
        # undecidable (issue #2014) the same way a collection with no
        # paths record at all is.
        return {resolves: nil} if paths.empty?
        return result
      end

      # The LEGACY-CORE collections are part of the ansible.builtin surface
      # this engine implements.
      if ns == "ansible" && LEGACY_CORE_COLLECTIONS.includes?(coll)
        return {resolves: true}
      end

      # The capture kept only routing/version data for this collection (it
      # provides none of the modules krikri runs): its own FQCN redirect can
      # still resolve the name, everything else stays undecidable - except a
      # leaf the captured release was probed for and provably does not ship.
      return {resolves: false} if captured_release_absent_modules.includes?(fqcn)
      if record
        if target = record.redirects["modules"]?.try(&.[leaf]?)
          result = chain_resolves?(target, seen)
          return result unless result[:resolves].nil?
        end
        if target = baked_redirects("modules")[fqcn]?
          result = chain_resolves?(target, seen)
          return result unless result[:resolves].nil?
        end
      end
      {resolves: nil}
    end

    # A captured collection's own resolution: the plugin file, then its
    # routing redirects, then the builtin runtime's FQCN redirect. The
    # captured tree IS real's first-copy view, so a file it does not carry
    # is definitively absent for real too. `redirects` is the record's
    # routing table, passed in because Collection is a private constant
    # there - this method only reads it.
    private def self.captured_collection_resolution(paths : Set(String),
                                                    redirects : Hash(String, Hash(String, String)),
                                                    leaf : String, fqcn : String, seen : Set(String)) : Resolution
      return {resolves: true} if collection_leaf_file?(paths, leaf)
      # A routing entry whose target the capture could not follow
      # (`community.general.proxmox_kvm` -> community.proxmox's release, kept
      # as routing data only) keeps the name undecidable: real's loader follows
      # the hop into a collection it HAS installed, so a file this tree does
      # not carry is not proof the name resolves nowhere.
      undecidable = false
      if target = redirects["modules"]?.try(&.[leaf]?)
        result = chain_resolves?(target, seen)
        return result unless result[:resolves].nil?
        undecidable = true
      end
      # Names that moved collections keep a builtin-runtime entry even after
      # the source collection dropped them.
      if target = baked_redirects("modules")[fqcn]?
        result = chain_resolves?(target, seen)
        return result unless result[:resolves].nil?
        undecidable = true
      end
      {resolves: undecidable ? nil : false}
    end

    private def self.collection_leaf_file?(paths : Set(String), leaf : String) : Bool
      # A dotted leaf is not a file name at all: ansible-core's FQCR
      # grammar reads it as subdir segments (below the plugin-type dir) plus
      # the resource.
      return collection_subdir_leaf_file?(paths, leaf) if leaf.includes?('.')
      paths.includes?("plugins/modules/#{leaf}.py")
    end

    # An FQCR may carry plugin-type SUBDIR segments
    # (`ns.coll.subdir.resource`), and ansible-core resolves one by
    # importing `ansible_collections.ns.coll.plugins.modules.<subdirs>` as
    # a package and looking the resource up beside it. A subdir segment naming
    # a plugin FILE (plugins/modules/subdir.py) is imported as a package
    # whose dirname is the plugin-type directory itself, so the resource
    # lookup happens in that directory: that is why
    # `community.general.locale_gen.locale_gen` resolves to
    # plugins/modules/locale_gen.py and RUNS it (live-verified against
    # ansible-core 2.21.6 - lifeofguenter.reset_locale, issue #1253).
    private def self.collection_subdir_leaf_file?(paths : Set(String), leaf : String) : Bool
      segments = leaf.split('.')
      resource = segments.pop
      return false if segments.empty? || resource.empty?

      base = "plugins/modules"
      segments.each_with_index do |segment, index|
        nested = "#{base}/#{segment}"
        if paths.any? { |path| path.starts_with?("#{nested}/") }
          base = nested
          next
        end
        return false unless index == segments.size - 1 && paths.includes?("#{base}/#{segment}.py")
        return plugin_resource_file?(paths, base, resource)
      end
      plugin_resource_file?(paths, base, resource)
    end

    # The resource file beside a resolved subdir "package": modules load
    # extension-lessly (exact name, then a fuzzy `<resource>.*` match
    # excluding MODULE_IGNORE_EXTS).
    private def self.plugin_resource_file?(paths : Set(String), base : String, resource : String) : Bool
      exact = "#{base}/#{resource}"
      return true if paths.includes?(exact)
      paths.any? do |path|
        path.starts_with?("#{exact}.") && !path[(exact.size + 1)..].includes?('/') &&
          !MODULE_IGNORE_EXTS.any? { |ext| path.ends_with?(ext) }
      end
    end

    # Whether real's loader resolves `name` as an FQCR whose subdir segments
    # sit below the captured collection's plugins/modules/ dir (see
    # collection_subdir_leaf_file?). The parser uses this to map such a name
    # onto the resource module it actually runs.
    def self.fqcr_subdir_resolves?(name : String) : Bool
      parts = name.split('.')
      return false if parts.size < 4
      return false if builtin_core_namespace?(parts[0], parts[1])
      paths = CollectionRuntimeData.collection("#{parts[0]}.#{parts[1]}").try(&.paths) || return false
      collection_subdir_leaf_file?(paths, parts[2..].join('.'))
    end

    # Role-private / playbook-adjacent `library/<name>` module source - the
    # same lookup PythonModuleRunner.find_source performs at run time (any
    # extension except Ansible's MODULE_IGNORE_EXTS), so the parse-time
    # checks never fire for a module the runner would actually execute.
    def self.library_module?(name : String, role_path : String?, playbook_dir : String?) : Bool
      short = name.rpartition('.')[2]
      return false if short.empty?

      roots = local_plugin_roots("library", role_path, playbook_dir)
      # ansible's configured module path (ansible.cfg `[defaults] library` /
      # ANSIBLE_LIBRARY) is searched after the role- and playbook-local
      # extra dirs.
      roots.concat(AnsibleConfig.library_paths || [] of String)

      roots.each do |root|
        return true if File.file?(File.join(root, "#{short}.py"))
        return true if File.file?(File.join(root, short))
        # File.file? follows symlinks, so a dangling one (an uninitialised
        # git submodule target) never counts as a module file.
        found = Dir.glob(File.join(root, "#{short}.*")).sort.any? do |other|
          File.file?(other) && !MODULE_IGNORE_EXTS.any? { |ext| other.ends_with?(ext) }
        end
        return true if found
      end
      false
    end

    # The action-plugin analogue of library_module?: ansible resolves a bare
    # action name to a role's (or the playbook's) own
    # `action_plugins/<short>.py` at load time (issue #517:
    # gwerlas.libvirt's `warn:` handler). Only `.py` files count here -
    # unlike `library/`, action plugins cannot be extensionless shell
    # scripts.
    private def self.local_action_plugin?(name : String, role_path : String?, playbook_dir : String?) : Bool
      short = name.rpartition('.')[2]
      return false if short.empty?

      roots = local_plugin_roots("action_plugins", role_path, playbook_dir)
      roots.concat(PythonFilterRunner.configured_roots("action", "ANSIBLE_ACTION_PLUGINS"))

      roots.any? { |root| File.file?(File.join(root, "#{short}.py")) }
    end

    # The role/playbook-local search roots for a plugin subdir, nearest
    # first: this role's own dir, every role loaded so far (ansible keeps
    # a role's plugin dirs on the search path for the rest of the run),
    # then the playbook-adjacent dir. Shared by library_module? and
    # local_action_plugin?. Callers append their configured roots after.
    private def self.local_plugin_roots(subdir : String, role_path : String?, playbook_dir : String?) : Array(String)
      roots = [] of String
      roots << File.join(role_path, subdir) if role_path && !role_path.empty?
      roots.concat(PythonFilterRunner.loaded_role_roots(subdir))
      roots << File.join(playbook_dir, subdir) if playbook_dir && !playbook_dir.empty?
      roots
    end

    # A role's own meta/main.yml `collections:` list - the role's
    # declaration of the collections its bare module names resolve through,
    # which ansible-core folds into the task's collection search
    # (live-verified vs 2.19.11: a role declaring
    # `collections: [community.crypto]` resolves its bare `x509_certificate:`
    # task). Memoized per role path; a role with no meta/main.yml or an
    # unreadable one contributes nothing.
    def self.role_meta_collections(role_path : String?) : Array(String)
      return [] of String unless role_path
      cached = @@role_meta_collections[role_path]?
      return cached if cached

      collections = [] of String
      meta = File.join(role_path, "meta", "main.yml")
      if File.file?(meta)
        if list = YAML.parse(File.read(meta))["collections"]?.try(&.as_a?)
          list.each do |entry|
            name = entry.as_s?
            collections << name if name
          end
        end
      end
      @@role_meta_collections[role_path] = collections
      collections
    rescue
      # An unreadable/malformed meta declares no collections. Not memoized,
      # so a later spec can fix the file and retry the read.
      [] of String
    end
  end
end
