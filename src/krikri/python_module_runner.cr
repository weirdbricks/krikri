require "json"
require "base64"
require "set"
require "yaml"
require "./collection_index"
require "./bigint_json"
require "./version"
require "./plugin_helpers/python_lib_gate"
require "./plugin_helpers/internal_params"

# Runner for `library/*.py` modules: a role's own `library/`, the
# playbook-adjacent `library/`, a module file a playbook-adjacent
# collection tree ships, and the unported-family import gates below.
# Ansible executes these as ordinary Python on the target; this runner
# delegates to the target's own python3 (no Python is embedded or
# reimplemented here) and ships the source - plus what its
# ansible.module_utils / collection module_utils imports need - through
# the same plugin-binary transport everything else uses (see
# plugins/py_module.cr), so local and SSH connections both work.
module Krikri
  module PythonModuleRunner
    extend self

    # Extensions Ansible's legacy module finder never matches a
    # module name against (ansible-core's MODULE_IGNORE_EXTS) - a
    # DOCUMENTATION stub beside a script of the same name must never
    # win over the script.
    MODULE_IGNORE_EXTS = %w[.pyc .pyo .swp .bak ~ .rpm .md .txt .rst .yaml .yml .ini]

    # The plugin-config keys older module-arg builders also stripped; the
    # rest of the engine-internal namespace lives in InternalParams.
    private def internal_param_key?(key : String) : Bool
      key.in?("check_mode", "diff_mode") || PluginHelpers::InternalParams.engine_key?(key)
    end

    # Short module name for the FQCN spellings a task can write
    # (`sr_fingerprint`, `linux_system_roles.sr_fingerprint`, ...).
    def short_name(module_name : String) : String
      module_name.rpartition('.')[2]
    end

    # ansible's own text for a module_utils import its AnsiballZ builder
    # could not resolve (module_common.py's _find_module_utils), with the
    # candidate list spelled the way that message's Python repr spells it
    # - single quotes, comma-and-space separated.
    def module_support_code_error(module_fqn : String, candidates : Array(String)) : String
      looked_for = candidates.map { |name| "'#{name}'" }.join(", ")
      "Could not find imported module support code for #{module_fqn}. Looked for ([#{looked_for}])"
    end

    # Finds a role-private module source for *module_name*, or nil.
    # Search order, first match wins (Ansible's own nearest-first
    # order): the current role's own `library/`, then the `library/`
    # dir of every role loaded so far (ansible adds a role's library/
    # to the module path at Role.load and keeps it for the rest of the
    # run), then the playbook-adjacent `library/`, then the configured
    # module path (ansible.cfg `[defaults] library` / ANSIBLE_LIBRARY,
    # issue #1478).
    #
    # Takes the role's ROOT directory directly (`task.role_path`, always
    # set - see role_loader.cr), not `role_files_dir` (only set when the
    # role actually ships a `files/` subdirectory).
    def find_source(module_name : String, role_path : String?, playbook_dir : String?) : String?
      short = short_name(module_name)
      return nil if short.empty?

      roots = [] of String
      roots << File.join(role_path, "library") if role_path
      roots.concat(PythonFilterRunner.loaded_role_roots("library"))
      roots << File.join(playbook_dir, "library") if playbook_dir && !playbook_dir.empty?
      # The configured module path (ansible.cfg `[defaults] library` /
      # ANSIBLE_LIBRARY) sits after the role/playbook extra dirs, the
      # same order ansible's loader uses (issue #1478).
      roots.concat(AnsibleConfig.library_paths || [] of String)

      roots.each do |root|
        candidate = File.join(root, "#{short}.py")
        return candidate if File.file?(candidate)
        # Extensionless module file - Ansible's own action-plugin
        # module finder accepts any file in library/ regardless of
        # extension (the shebang line determines the interpreter;
        # kunik.deploy-metadata's own library/deployment_facts has no
        # .py extension and ansible-playbook ran it fine).
        extensionless = File.join(root, short)
        return extensionless if File.file?(extensionless)
        # Any OTHER extension: Ansible's legacy module finder indexes
        # every file in the search dir by its basename-minus-extension,
        # excluding only MODULE_IGNORE_EXTS (ansible-core loader.py
        # _find_plugin) - so library/timesync_provider.sh IS the
        # timesync_provider module.
        Dir.glob(File.join(root, "#{short}.*")).sort.each do |other|
          next if MODULE_IGNORE_EXTS.any? { |ext| other.ends_with?(ext) }
          return other
        end
      end
      nil
    end

    # A module FILE the playbook-adjacent collection tree ships, for a task
    # name that is either a collection FQCN (`ns.coll.thing_mod`) or a bare
    # name one of the task's scoped collections answers. The caller only asks
    # once the name resolved to nothing native, which is what makes real's
    # collection lookup win over a same-named builtin (issue #2816): the
    # adjacent tree is play INPUT, the only collection source this engine may
    # read (see CollectionIndex's header), and a name it answers runs here
    # through py_module exactly like a role's own library/ file.
    #
    # A FQCN's subdir segments are package directories under plugins/modules/
    # (real's module loader maps `ns.coll.sub.mod` onto sub/mod.py).
    def collection_source(module_name : String, collections : Array(String)?,
                          playbook_dir : String?) : String?
      collection_plugin_source(module_name, collections, playbook_dir, "modules")
    end

    # The ACTION-plugin counterpart of #collection_source: real resolves a
    # task's action plugin before its module, so a scoped collection's (or an
    # explicit FQCN's) `plugins/action/<name>.py` is what runs for the task
    # (issue #2821). The caller hands the file to PythonActionRunner, the
    # same controller-side path a role's own action_plugins/ file takes.
    def collection_action_source(module_name : String, collections : Array(String)?,
                                 playbook_dir : String?) : String?
      collection_plugin_source(module_name, collections, playbook_dir, "action")
    end

    private def self.collection_plugin_source(module_name : String, collections : Array(String)?,
                                              playbook_dir : String?, kind : String) : String?
      return nil if playbook_dir.nil? || playbook_dir.empty?
      parts = module_name.split('.')
      if parts.size >= 3
        return adjacent_collection_plugin_file(playbook_dir, parts[0], parts[1], parts[2..], kind)
      end
      collections.try(&.each do |collection|
        collection_parts = collection.split('.')
        next if collection_parts.size < 2
        next if collection_parts[0] == "ansible" && {"builtin", "legacy"}.includes?(collection_parts[1])
        if found = adjacent_collection_plugin_file(playbook_dir, collection_parts[0], collection_parts[1], [module_name], kind)
          return found
        end
      end)
      nil
    end

    private def self.adjacent_collection_plugin_file(playbook_dir : String, namespace : String,
                                                     collection : String, resource : Array(String),
                                                     kind : String) : String?
      return nil if namespace.empty? || collection.empty? || resource.empty?
      candidate = File.join(playbook_dir, "collections", "ansible_collections",
        namespace, collection, "plugins", kind, resource.join(File::SEPARATOR)) + ".py"
      File.file?(candidate) ? candidate : nil
    end

    # A role (or the playbook tree) shipping its OWN custom module_utils
    # packages - e.g. linux-system-roles.storage's beside its
    # library/blivet.py. Ansible's AnsiballZ wrapper bundles the role's
    # own module_utils tree into the zipapp alongside the module source
    # so the import resolves. Roots mirror find_source's: nearest-first
    # (`<role_root>/module_utils/`, then playbook-adjacent); a relative
    # path found under an earlier root shadows the same path under a
    # later one. Collections are NOT part of this surface: a collection
    # module importing its own utils uses the
    # `ansible_collections.<ns>.<coll>.plugins.module_utils.*` namespace
    # (resolve_collection_module_utils below).
    #
    # Returns RELATIVE path (under module_utils/) -> absolute source path,
    # empty when neither root exists (the common case - zero overhead, the
    # caller sends no extra payload at all). Only regular files travel;
    # .pyc/.pyo caches are skipped the way MODULE_IGNORE_EXTS skips junk
    # in find_source.
    def collect_module_utils_files(role_path : String?, playbook_dir : String?) : Hash(String, String)
      roots = [] of String
      roots << File.join(role_path, "module_utils") if role_path
      roots << File.join(playbook_dir, "module_utils") if playbook_dir && !playbook_dir.empty?

      files = Hash(String, String).new
      roots.each do |root|
        next unless Dir.exists?(root)
        Dir.glob(File.join(root, "**", "*")).sort.each do |path|
          next unless File.file?(path)
          next if path.ends_with?(".pyc") || path.ends_with?(".pyo")
          rel = Path.new(path).relative_to?(Path.new(root))
          next unless rel
          key = rel.to_s
          files[key] = path unless files.has_key?(key)
        end
      end
      files
    end

    # Absolute `from ansible_collections.ns.coll.plugins.module_utils.x
    # import y` / `import ansible_collections...` reference.
    COLLECTION_MODULE_UTILS_FROM =
      /\A\s*from\s+(ansible_collections\.[\w.]+)\s+import\s+(.+?)\s*\z/
    COLLECTION_MODULE_UTILS_PLAIN =
      /\A\s*import\s+(ansible_collections\.[\w.]+)/
    # A relative import inside a collection module_utils file, which the
    # payload must carry too (amazon.aws' retries.py does `from .cloud
    # import CloudRetry`).
    RELATIVE_MODULE_UTILS_FROM = /\A\s*from\s+(\.+[\w.]*)\s+import\s+(.+?)\s*\z/
    # Redirect-chain depth cap for a collection's
    # plugin_routing.module_utils table; no real chain comes close, the
    # cap only stops a cycle.
    MAX_REDIRECT_HOPS = 12

    # Collection module_utils a module's `ansible_collections.*` imports
    # need ON THE TARGET. Real ansible's AnsiballZ wrapper never requires
    # the collection to be installed where the module runs: its
    # recursive_finder follows every import into the zipapp it ships, so
    # a custom module built on amazon.aws' AnsibleAWSModule runs on a
    # host with no collections installed at all (issue #1476).
    #
    # Returns target-relative path (already under the module's work dir)
    # -> absolute controller source path. Empty when the module imports no
    # collection module_utils, or when the collection is not installed on
    # the controller - real ansible fails identically then, since it has
    # nothing to bundle either (resolve_collection_module_utils reports
    # that failure; this wrapper is the payload half alone).
    def collect_collection_module_utils_files(source : String, roots : Array(String)? = nil) : Hash(String, String)
      resolve_collection_module_utils(source, roots).files
    end

    # One `ansible_collections.<ns>.<coll>.plugins.module_utils...`
    # import a module payload needs: the full dotted path, whether a
    # `from <pkg> import name` leaves the leaf ambiguous (a submodule OR
    # an attribute of the package - ansible tries the submodule spelling
    # first, then the package), and whether the import sits inside a
    # block, which ansible's ModuleDepFinder treats as best-effort
    # (`if depth: optional`): a nested import that resolves nowhere
    # never fails the build, while a top-level one does.
    record ModuleUtilsImport, parts : Array(String), ambiguous : Bool, optional : Bool

    # A module's collection module_utils payload as the CONTROLLER
    # resolves it: `files` is what to stage (target-relative path ->
    # controller source), `missing` the candidate names of the first
    # required import nothing resolves - ansible's own error list - or
    # nil when the payload builds.
    record CollectionModuleUtils, files : Hash(String, String), missing : Array(String)?

    # Where ansible's AnsiballZ builder resolves each collection
    # module_utils import, and what a module's payload therefore carries.
    #
    # ansible walks the module (and every module_utils file it pulls in)
    # on the CONTROLLER and fails the task there before it ships
    # anything: "Could not find imported module support code for
    # <module>. Looked for ([...])" (module_common.py's
    # _find_module_utils). That build-time failure is the whole point of
    # the `missing` half (issue #2172).
    #
    # A collection whose own meta/runtime.yml moves a module_utils
    # elsewhere (community.general's `docker.common:
    # redirect: community.docker.common`) resolves to the TARGET: ansible
    # generates a `sys.modules` alias shim for the moved name and the
    # builder re-scans that shim, so when the target collection does not
    # carry the file the error names the target, never the
    # redirected-away source. Reading that routing table is python
    # plugin-execution support like the rest of this method (ansible
    # reads the same file from the same install to build the payload),
    # not baked reference data.
    def resolve_collection_module_utils(source : String, roots : Array(String)? = nil) : CollectionModuleUtils
      files = Hash(String, String).new
      collections = Hash(String, String?).new
      routing = Hash(String, YAML::Any?).new
      seen = Set(String).new
      pending = [] of ModuleUtilsImport

      collection_dir_for = ->(namespace : String, collection : String) do
        fq = "#{namespace}.#{collection}"
        collections[fq] = collection_dir(namespace, collection, roots) unless collections.has_key?(fq)
        collections[fq]
      end

      module_utils_dir = ->(dotted : String) do
        parts = dotted.split('.')
        dir = collection_dir_for.call(parts[1], parts[2])
        dir ? File.join(dir, "plugins", "module_utils") : nil
      end

      scan = ->(fq : String, package : Array(String), text : String) do
        text.each_line do |line|
          # A nested import cannot fail ansible's build; indentation is
          # the line-level stand-in for the AST depth it keys that on.
          optional = line.lstrip != line
          if match = COLLECTION_MODULE_UTILS_FROM.match(line)
            own, rest = collection_import_parts(match[1])
            next if own.empty?
            # ansible records ONLY the `pkg.name` spelling for a
            # `from pkg import name`, flagged ambiguous so the package
            # itself is still tried as the second candidate.
            import_names(match[2]).each do |name|
              next unless name.matches?(/\A\w+\z/)
              pending << ModuleUtilsImport.new(module_utils_parts(own, rest + [name]), true, optional)
            end
          elsif match = COLLECTION_MODULE_UTILS_PLAIN.match(line)
            own, rest = collection_import_parts(match[1])
            next if own.empty?
            pending << ModuleUtilsImport.new(module_utils_parts(own, rest), false, optional) unless rest.empty?
          elsif !fq.empty? && (match = RELATIVE_MODULE_UTILS_FROM.match(line))
            points = match[1].count('.')
            base = package[0, Math.max(package.size - (points - 1), 0)] + relative_parts(match[1])
            import_names(match[2]).each do |name|
              next unless name.matches?(/\A\w+\z/)
              pending << ModuleUtilsImport.new(module_utils_parts(fq, base + [name]), true, optional)
            end
          end
        end
      end

      # The module source itself imports by absolute path only; its
      # package context is empty.
      scan.call("", [] of String, source)

      # ansible sorts its pending list and takes the front each round,
      # which is what decides WHICH unresolved import the message names.
      until pending.empty?
        pending.sort_by!(&.parts)
        entry = pending.shift
        next if entry.parts.size < 6
        key = entry.parts.join('.')
        next if seen.includes?(key)
        seen << key

        candidates = entry.ambiguous && entry.parts.size > 6 ? [entry.parts, entry.parts[0, entry.parts.size - 1]] : [entry.parts]
        resolved = false
        redirect_target = nil
        candidates.each do |candidate|
          namespace, collection = candidate[1], candidate[2]
          next unless collection_dir_for.call(namespace, collection)

          # ansible tries the collection's own routing redirect BEFORE the
          # file (redirect_first), and a redirect stands in for the source
          # even when a file sits there.
          if target = module_utils_redirect_target(candidate, roots, routing)
            redirect_target = target
            # The target is installed, so ansible's sys.modules shim makes
            # the import work. That shim is controller-generated payload
            # this runner does not stage yet, so no file travels here -
            # but the import is NOT unresolved, so it must not fail the
            # build below.
            target_dir = module_utils_dir.call(target.join('.'))
            resolved = !(target_dir && collection_module_file(target_dir, target[5..])).nil?
            break
          end

          dir = module_utils_dir.call(candidate.join('.'))
          next unless dir
          if found = collection_module_file(dir, candidate[5..])
            path, package = found
            staged = path[(dir.size + 1)..]
            files["ansible_collections/#{namespace}/#{collection}/plugins/module_utils/#{staged}"] = path
            scan.call("#{namespace}.#{collection}", package, File.read(path))
            resolved = true
            break
          end
        end
        next if resolved
        # A nested import nothing resolves is best-effort for ansible and
        # for this runner alike.
        next if entry.optional
        # ansible raises on the first required import it cannot resolve,
        # naming every candidate spelling it tried - and the redirect
        # TARGET when a redirect sent it there.
        names = redirect_target ? [redirect_target.join('.')] : candidates.map(&.join('.'))
        return CollectionModuleUtils.new(files, names)
      end

      CollectionModuleUtils.new(files, nil)
    end

    # Splits the names of an `import a, b as c` clause, dropping the
    # trailing comment and parentheses.
    private def import_names(text : String) : Array(String)
      cleaned = text.split('#').first.strip.strip("() ")
      cleaned.split(',').map do |entry|
        entry.strip.split(/\s+as\s+/).first.strip
      end
    end

    # The dotted tail of a relative import spec: "." -> [], ".cloud" ->
    # ["cloud"], "..sub.mod" -> ["sub", "mod"].
    private def relative_parts(spec : String) : Array(String)
      tail = spec.lstrip('.')
      tail.empty? ? [] of String : tail.split('.')
    end

    # `ansible_collections.<ns>.<coll>.plugins.module_utils.<rest>` -> the
    # collection's `ns.coll` and the parts below module_utils, both empty
    # for an import outside a collection's module_utils.
    private def collection_import_parts(dotted : String) : {String, Array(String)}
      parts = dotted.split('.')
      return {"", [] of String} if parts.size < 5 || parts[3] != "plugins" || parts[4] != "module_utils"
      {"#{parts[1]}.#{parts[2]}", parts[5..]}
    end

    # The full dotted-path parts of a collection module_utils import, the
    # shape ansible's builder keys its pending list on.
    private def module_utils_parts(own : String, rest : Array(String)) : Array(String)
      ["ansible_collections"] + own.split('.') + ["plugins", "module_utils"] + rest
    end

    # The collection directory (`<tree>/<ns>/<coll>`) under the first
    # search root that has it, or nil.
    private def collection_dir(namespace : String, collection : String,
                               roots : Array(String)? = nil) : String?
      (roots || CollectionIndex.roots).each do |root|
        trimmed = root.chomp('/')
        tree = File.basename(trimmed) == "ansible_collections" ? trimmed : File.join(trimmed, "ansible_collections")
        dir = File.join(tree, namespace, collection)
        return dir if Dir.exists?(dir)
      end
      nil
    end

    # The module_utils path a collection's own `meta/runtime.yml`
    # plugin_routing.module_utils redirect moves `parts` to, following a
    # chain of them, or nil when `parts` is not redirected. ansible reads
    # the same table from the same install (the collection package's own
    # metadata) to decide what a module_utils import means.
    private def module_utils_redirect_target(parts : Array(String), roots : Array(String)?,
                                             routing : Hash(String, YAML::Any?)) : Array(String)?
      current = parts
      target = nil
      MAX_REDIRECT_HOPS.times do
        dir = collection_dir(current[1], current[2], roots)
        break unless dir
        redirect = module_utils_routing_redirect(dir, current[5..].join('.'), routing)
        break unless redirect
        moved = redirected_module_utils_parts(redirect)
        break unless moved
        target = moved
        current = moved
      end
      target
    end

    # A collection's module_utils routing entry for `remainder` (the
    # dotted path below module_utils), or nil. ansible looks the whole
    # remainder up as ONE key (`docker.common`), which is why only an
    # exact entry ever redirects.
    private def module_utils_routing_redirect(collection_dir : String, remainder : String,
                                              routing : Hash(String, YAML::Any?)) : String?
      unless routing.has_key?(collection_dir)
        path = File.join(collection_dir, "meta", "runtime.yml")
        table = nil.as(YAML::Any?)
        if File.file?(path)
          begin
            table = YAML.parse(File.read(path))["plugin_routing"]?.try(&.["module_utils"]?)
          rescue YAML::ParseException
            # A collection whose runtime.yml does not parse is ansible's
            # own load error, not something this runner models.
            table = nil
          end
        end
        routing[collection_dir] = table
      end
      entries = routing[collection_dir]?
      return nil unless entries
      entry = entries[remainder]?
      return nil unless entry
      # A tombstoned module_utils raises its own "has been removed" error
      # in ansible; reporting it as an unresolvable import here would
      # replace one divergence with another, so it stays unmodelled.
      return nil if entry["tombstone"]?
      entry["redirect"]?.try(&.as_s?)
    end

    # A routing redirect target (`community.docker.common`) as the full
    # module_utils parts ansible expands it into.
    private def redirected_module_utils_parts(redirect : String) : Array(String)?
      return redirect.split('.') if redirect.starts_with?("ansible_collections.")
      parts = redirect.split('.')
      return nil if parts.size < 3
      ["ansible_collections", parts[0], parts[1], "plugins", "module_utils"] + parts[2..]
    end

    # A module path (e.g. ["retries"], ["_autoscaling", "foo"]) under a
    # module_utils dir -> {file, its package parts}. A package's
    # __init__.py is the module itself, so imports inside it resolve
    # relative to the package, not its parent.
    private def collection_module_file(dir : String, parts : Array(String)) : {String, Array(String)}?
      rel = parts.join('/')
      py = File.join(dir, "#{rel}.py")
      return {py, parts[0, parts.size - 1]} if File.file?(py)
      init = File.join(dir, rel, "__init__.py")
      return {init, parts} if File.file?(init)
      nil
    end

    # Directories to put on a custom module's PYTHONPATH so an
    # `ansible_collections.*` import resolves the way real ansible's
    # module payload provides it. Real ansible never needs the
    # collections importable on the target: its AnsiballZ wrapper
    # bundles every ansible_collections import INTO the zipapp it ships,
    # so a module doing `from
    # ansible_collections.amazon.aws.plugins.module_utils.retries
    # import AWSRetry` runs on a python that cannot import the
    # collection at all. This runner executes the raw script with the
    # target's python instead, so the controller's collection roots
    # (CollectionIndex.roots) must ride the PYTHONPATH for local runs
    # (issue #692). A root may name either a collections
    # ROOT (a directory CONTAINING an ansible_collections/ tree) or a
    # path pointing directly AT an ansible_collections dir - Python
    # needs the PARENT of ansible_collections on sys.path either way.
    # Roots whose tree is absent are dropped (CollectionIndex keeps the
    # two default locations even when they don't exist); `roots` is a
    # test seam so a spec can pin the mapping without touching the
    # process-wide collection env.
    def self.collection_import_roots(roots : Array(String)? = nil) : Array(String)
      mapped = (roots || CollectionIndex.roots).flat_map do |root|
        trimmed = root.chomp('/')
        # A collections root IS the PYTHONPATH entry; a path pointing AT
        # the ansible_collections dir contributes its parent instead.
        File.basename(trimmed) == "ansible_collections" ? [File.dirname(trimmed)] : [trimmed]
      end
      existing = mapped.select { |dir| Dir.exists?(File.join(dir, "ansible_collections")) }
      existing.uniq
    end

    # The legacy module-boilerplate marker: a module leaving
    # `#<<INCLUDE_ANSIBLE_MODULE_COMMON>>` in its source expects the
    # controller to splice the module_utils bundle in at that spot;
    # ansible-core's modularizer replaces it with
    # `from ansible.module_utils.basic import *` and then classifies
    # the module as NEW-style (issue #543).
    MODULE_COMMON_MARKER = "#<<INCLUDE_ANSIBLE_MODULE_COMMON>>"

    # Ansible's own new-style detection (module_common.py
    # _find_module_utils): a module importing ansible.module_utils - or
    # one carrying the legacy INCLUDE marker, which the modularizer
    # rewrites into `from ansible.module_utils.basic import *` - gets
    # its args as a JSON dict (via the ANSIBLE_MODULE_ARGS env var its
    # basic.py reads when no argv is given); everything else is
    # old-style key=value argv.
    #
    # NEW_STYLE_PYTHON_MODULE_RE (module_common.py) is the whole rule,
    # ported verbatim: the search is a regex over the source text, not an
    # import parser, so it also fires on an import-shaped line inside a
    # comment or string (ansible's own false positive, kept on purpose),
    # and it does NOT fire on a bare mention such as `ansible.module_utils.basic`
    # in prose - which is why the substring checks this replaced
    # misclassified a comment-only mention as new-style (issue #3420).
    # The collection alternatives count a module_utils import of
    # `ansible_collections.<ns>.<coll>.plugins.module_utils...` as
    # new-style too - a module built on amazon.aws' AnsibleAWSModule gets
    # its args on stdin JSON like any module_utils importer (issue #955).
    # The relative `from ..module_utils import x` form counts as well.
    NEW_STYLE_PYTHON_MODULE_RE = /(?:from +\.{2,} *module_utils.* +import |from +ansible_collections\.[^.]+\.[^.]+\.plugins\.module_utils.* +import |import +ansible_collections\.[^.]+\.[^.]+\.plugins\.module_utils.*|from +ansible\.module_utils.* +import |import +ansible\.module_utils\.)/

    def new_style?(source : String) : Bool
      source.includes?(MODULE_COMMON_MARKER) ||
        source.matches?(NEW_STYLE_PYTHON_MODULE_RE)
    end

    # The modularizer step itself: swap the legacy marker for the
    # import the marker stood for, exactly as _find_module_utils does
    # before anything else looks at the source. A module without the
    # marker comes back untouched.
    def modularize(source : String) : String
      source.includes?(MODULE_COMMON_MARKER) ? source.gsub(MODULE_COMMON_MARKER, "from ansible.module_utils.basic import *") : source
    end

    # One synthesized gate module for an unported module family. `source` is
    # Python this engine runs on the TARGET in place of the family's own
    # module, to reproduce the failure the family's Python dependency causes.
    record ImportGate, source : String

    # The key every gate reports when its libraries DO import: nothing is
    # missing, so real's module would have gone on to do work this engine does
    # not implement, and the caller falls back to the designed
    # unavailable-module skip. One key for every family keeps that test in one
    # place (Krikri::TaskExecutor#import_gate_passed?).
    GATE_LIBS_PRESENT = "_krikri_gate_libs_present"

    # The synthesized gate module for an unported `k8s` reference
    # (kubernetes.core.k8s and its renames). The module family imports the
    # `kubernetes` client library at MODULE level, so on a target without
    # it real ansible fails the task with basic.py's missing_required_lib
    # text before the module ever looks at its arguments or a cluster.
    # Running this gate on the TARGET (through the same py_module
    # transport a role-private library/ module takes) reproduces that
    # failure with the target's OWN hostname and interpreter (issue
    # #1155). Its imports of the deprecated _text helpers are the
    # collection's own, so the run's [DEPRECATION WARNING] lines reproduce
    # too. When the library IS importable the gate reports the sentinel:
    # the module would then go on to talk to a cluster, which this engine
    # does not implement, so the caller falls back to the
    # unavailable-module skip.
    def self.k8s_import_gate_source : String
      <<-PYTHON
        #!/usr/bin/python3
        from ansible.module_utils._text import to_native, to_bytes, to_text
        # missing_required_lib comes from the same shim basic.py the gate
        # imports AnsibleModule from: one copy of the wording (see
        # BASIC_PY_SHIM) instead of a second inline transcription of it.
        from ansible.module_utils.basic import AnsibleModule, missing_required_lib

        try:
            import kubernetes
            KUBERNETES_IMPORTABLE = True
        except ImportError:
            KUBERNETES_IMPORTABLE = False


        def main():
            # The module family supports check mode (real runs it under
            # --check, which is where its import failure shows), so the
            # shim's own supports_check_mode gate must not skip the body.
            module = AnsibleModule(argument_spec={}, supports_check_mode=True)
            if not KUBERNETES_IMPORTABLE:
                module.fail_json(msg=missing_required_lib("kubernetes"))
            module.exit_json(changed=False, #{GATE_LIBS_PRESENT}=True)


        main()
        PYTHON
    end

    # The same gate for `community.libvirt.virt`. The module imports
    # `libvirt` (then `lxml`) at MODULE level and fails with its own
    # "<library> module is not importable" text before it touches a
    # domain, under --check too because it declares
    # supports_check_mode=True (issue #1742). The checks run in virt.py's
    # own order (libvirt before lxml), and the deprecated `to_native`
    # import that closes the module's import block is reproduced so the
    # run prints real's [DEPRECATION WARNING] line. When both libraries
    # import, the caller falls back to the unavailable-module skip.
    def self.libvirt_import_gate_source : String
      <<-PYTHON
        #!/usr/bin/python3
        try:
            import libvirt
            from libvirt import libvirtError
            HAS_VIRT = True
        except ImportError:
            HAS_VIRT = False

        try:
            from lxml import etree
            HAS_XML = True
        except ImportError:
            HAS_XML = False

        from ansible.module_utils.basic import AnsibleModule
        from ansible.module_utils._text import to_native


        def main():
            # virt.py declares supports_check_mode=True (real runs it under
            # --check, which is where its import failure shows), so the
            # shim's own supports_check_mode gate must not skip the body.
            module = AnsibleModule(argument_spec={}, supports_check_mode=True)
            if not HAS_VIRT:
                module.fail_json(
                    msg='The `libvirt` module is not importable. Check the requirements.'
                )
            if not HAS_XML:
                module.fail_json(
                    msg='The `lxml` module is not importable. Check the requirements.'
                )
            module.exit_json(changed=False, #{GATE_LIBS_PRESENT}=True)


        main()
        PYTHON
    end

    # The gate for the openstack.cloud family, which ansible-core's
    # builtin runtime reaches from the legacy bare `os_*` spellings.
    # Every module in the collection builds on the collection's
    # OpenStackModule, whose __init__ fails the task when `openstack`
    # does not import - before any OpenStack work (issue #2401). Only
    # the sdk's import is reproduced: the collection's own argument
    # validation, its sdk-version floor and the OpenStack API work
    # behind them are the module's, and this engine has no spec for them.
    def self.openstack_cloud_import_gate_source : String
      <<-PYTHON
        #!/usr/bin/python3
        from ansible.module_utils.basic import AnsibleModule

        try:
            import openstack
            OPENSTACKSDK_IMPORTABLE = True
        except ImportError:
            OPENSTACKSDK_IMPORTABLE = False


        def main():
            # An openstack.cloud module declares supports_check_mode=True
            # through its own module_kwargs, and the gate only runs where
            # real's module body does, so the shim must not skip it.
            module = AnsibleModule(argument_spec={}, supports_check_mode=True)
            if not OPENSTACKSDK_IMPORTABLE:
                module.fail_json(msg='openstacksdk is required for this module')
            module.exit_json(changed=False, #{GATE_LIBS_PRESENT}=True)


        main()
        PYTHON
    end

    # The spellings of `kubernetes.core.k8s` an unported task can carry:
    # the bare short name and the collection's own and pre-rename FQCNs.
    K8S_IMPORT_GATE_MODULES = Set{"k8s", "kubernetes.core.k8s", "community.kubernetes.k8s"}

    # The same for `community.libvirt.virt`. Only `virt` is listed:
    # virt_install reaches the same libvirt/lxml gate through the collection's
    # module_utils but makes none of virt.py's deprecated `_text` imports, and
    # virt_volume does not support check mode at all, so neither shares this
    # gate's exact output.
    LIBVIRT_IMPORT_GATE_MODULES = Set{"virt", "community.libvirt.virt"}

    OPENSTACK_CLOUD_PREFIX = "openstack.cloud."

    # The openstack.cloud modules that declare NO check-mode support in the
    # pinned release (2.4.1) - real's basic.py answers a --check run of one
    # with its plain "remote module (...) does not support check mode" skip,
    # so the module body never runs and there is no sdk import to reproduce.
    # Every other module in the collection passes
    # `supports_check_mode=True` through its own module_kwargs, which is why
    # this is a list of exceptions rather than a family-wide rule. Keyed on
    # the name real's redirect chain ENDS at: the legacy bare spellings roles
    # write (`os_keypair`, `os_client_config`, ...) all land on one of these.
    OPENSTACK_CLOUD_WITHOUT_CHECK_MODE = Set{
      "address_scope",
      "application_credential",
      "auth",
      "baremetal_deploy_template",
      "baremetal_inspect",
      "baremetal_node_action",
      "baremetal_port",
      "config",
      "dns_zone",
      "floating_ip",
      "identity_user",
      "image",
      "keypair",
      "network",
      "router",
      "server_volume",
      "subnet_pool",
    }

    # True when a --check run of `module_name` does no work at all because the
    # module's loader chain ends at an openstack.cloud module that declares no
    # check-mode support. Both the import-gate decision above and the
    # exit-4 "uses unimplemented plugin" accounting (the executor's
    # unavailable_module_without_check_mode?) ask this one question.
    def self.check_mode_skipped?(module_name : String) : Bool
      chain = CollectionIndex.module_redirect_chain(module_name)
      return false unless chain.starts_with?(OPENSTACK_CLOUD_PREFIX)
      OPENSTACK_CLOUD_WITHOUT_CHECK_MODE.includes?(chain.lchop(OPENSTACK_CLOUD_PREFIX))
    end

    # The one place a task's unported module becomes an import gate instead of
    # the unavailable-module skip. Keyed on the name the task wrote, except
    # for openstack.cloud: its own spellings are mostly the legacy bare
    # `os_*` ones, so that family is keyed on the name real's redirect chain
    # ends at (an already-final FQCN is left unchanged by it). `check_mode` is
    # the mode the task actually runs under: a family whose module declares no
    # check-mode support is answered by real with a plain skip there, before
    # the import the gate reproduces.
    def self.import_gate_for(module_name : String, check_mode : Bool) : ImportGate?
      if K8S_IMPORT_GATE_MODULES.includes?(module_name)
        return ImportGate.new(k8s_import_gate_source)
      end
      if LIBVIRT_IMPORT_GATE_MODULES.includes?(module_name)
        return ImportGate.new(libvirt_import_gate_source)
      end
      return nil unless CollectionIndex.module_redirect_chain(module_name).starts_with?(OPENSTACK_CLOUD_PREFIX)
      return nil if check_mode && check_mode_skipped?(module_name)
      ImportGate.new(openstack_cloud_import_gate_source)
    end

    # The interpreter real launches a module source with, as the ONE text
    # its shell command carries: module_common's _extract_interpreter
    # splits `#!/usr/bin/env python3` into the interpreter `/usr/bin/env`
    # plus the argument `python3`, and _get_shebang then only REPLACES the
    # interpreter when its basename is `python` (ansible_python_interpreter
    # or the discovery fact) - any other name keeps its own path unless an
    # `ansible_<name>_interpreter` var overrides it. The arguments always
    # stay as written, so a line like `#!/usr/bin/python -tt` keeps them
    # too.
    #
    # nil when the line is the bare `#!/usr/bin/python` the discovery path
    # already resolves (nothing new to say) or when the source carries no
    # interpreter line at all (a new-style module then defaults to
    # /usr/bin/python).
    #
    # Only the first line is read, so a caller already holding the source
    # needs no second read.
    def shebang_launch_text(source : String, vars : Hash(String, JSON::Any)?) : String?
      first = source.lines.first?
      return nil unless first && first.starts_with?("#!")
      words = first[2..].split(/\s+/).reject(&.empty?)
      return nil if words.empty?
      interpreter = words.shift
      name = File.basename(interpreter)
      if name == "python"
        return nil if words.empty?
        return ([Krikri.interpreter_from_vars(vars) || "/usr/bin/python"] + words).join(" ")
      end
      override = vars.try(&.["ansible_#{name}_interpreter"]?).try(&.as_s?)
      resolved = override.try { |value| value.strip.presence } || interpreter
      ([resolved] + words).join(" ")
    end

    # Ansible refuses to ship a module payload whose first line is
    # not a `#!` interpreter line: ActionBase._execute_module's
    # `if not module_shebang and module_style != 'binary'` guard raises
    # "module (name) is missing interpreter line" as a controller-side
    # AnsibleError (failed task, nothing executed on the target).
    # New-style modules are exempt in practice - the AnsiballZ wrapper
    # embeds its own shebang.
    def missing_interpreter_line?(source : String, new_style : Bool) : Bool
      !new_style && !source.lines.first?.try(&.starts_with?("#!"))
    end

    # The module's argument dict: the substituted task params (already
    # stringified by the parser) re-typed as JSON where they parse -
    # the parser JSON-encodes list/dict-valued params verbatim, so
    # `"['a','b']"` becomes a real array for the module, the way
    # Ansible passes typed args. Plus Ansible's own reserved
    # `_ansible_*` keys a new-style module's AnsibleModule reads.
    def build_module_args(params : Hash(String, String), check_mode : Bool, module_name : String, verbosity : Int32 = 0, diff_mode : Bool = false) : String
      args = Hash(String, JSON::Any).new
      args["_ansible_check_mode"] = JSON::Any.new(check_mode)
      # The task's EFFECTIVE diff mode (its diff: keyword over --diff, the
      # same value the action layer hands _update_module_args as
      # self._task.diff). basic.py surfaces it as module._diff, which a
      # module reads to decide whether to build its diff result (issue #3421).
      args["_ansible_diff"] = JSON::Any.new(diff_mode)
      # Ansible's action layer passes the run's verbosity with every
      # module call (plugins/action/__init__.py: "module_args['_ansible_verbosity']
      # = display.verbosity"), and real basic.py promotes it into the
      # self._verbosity attribute (PASS_VARS 'verbosity', default 0) -
      # a custom module reads the play's -v level back as
      # module._verbosity (issue #1108).
      args["_ansible_verbosity"] = JSON::Any.new(verbosity.to_i64)
      # Ansible's action base adds the invoked module's short name to the
      # args (plugins/action/__init__.py: "module_args['_ansible_module_name']
      # = module_name"), and real basic.py promotes it into self._name
      # (PASS_VARS 'module_name') - the name its own messages, including
      # the "remote module (name) does not support check mode" skip,
      # carry.
      args["_ansible_module_name"] = JSON::Any.new(module_name)
      params.each do |key, value|
        next if internal_param_key?(key)
        # A parser-marked non-string YAML literal (NON_STRING_PARAM_PREFIX)
        # decodes straight to its native JSON value - exactly what
        # typed_value would re-infer from the demoted text, so a role
        # module sees the same typed arg either way.
        if value == Krikri::NONE_SENTINEL
          args[key] = JSON::Any.new(nil)
        elsif native = Krikri.non_string_scalar(value)
          args[key] = native
        elsif quoted = Krikri.quoted_string_scalar(value)
          args[key] = JSON::Any.new(quoted)
        elsif members = Krikri.list_param_members(value)
          args[key] = JSON::Any.new(members)
        elsif members = typed_member_list(value)
          args[key] = members
        else
          args[key] = typed_value(value)
        end
      end
      # A bigint marker inside the args (a container param carrying a
      # wide int) must reach the module as a bare Python int, not the
      # marked string - wire_json rewrites ONLY the exact marked form, and
      # user strings are still escape-tokenised here (issue #3622), so a
      # literal user "\uE000bigint:123" cannot be rewritten. User tokens
      # are restored only after the marker rewrite, at the module boundary.
      encoded_args = Krikri.wire_json(args.to_json)
      Krikri.unescape_user_markers(encoded_args)
    end

    # The old-style key=value argv line (one entry per param).
    def build_kv_argv(params : Hash(String, String)) : Array(String)
      params.reject { |key, _| internal_param_key?(key) }
        .map do |key, value|
          # A parser-marked non-string YAML literal serializes the way
          # Ansible's str() would (bools as True/False) - see
          # NON_STRING_PARAM_PREFIX.
          if native = Krikri.non_string_scalar(value)
            "#{Krikri.unescape_user_markers(key)}=#{Krikri.unescape_user_markers(Krikri.python_str_scalar(native))}"
          else
            # A comma-joined list param's marked members must never reach
            # an old-style module's argv - Ansible stringifies a list k=v
            # arg to plain member text, and the sentinel is engine-internal
            # bookkeeping no module should ever see.
            "#{Krikri.unescape_user_markers(key)}=#{Krikri.unescape_user_markers(Krikri.strip_non_string_markers_in_value(value))}"
          end
        end
    end

    # A parser list param reconstructs to a real JSON array here: a
    # literal flat list rides LIST_PARAM_PREFIX directly (issue #3623),
    # and the legacy comma-joined wire carrying NON_STRING_MEMBER_PREFIX-
    # marked members still decodes member by member (issue #696: real
    # hands a role-local module `["{{ x }}", 1]` with an int x as
    # [5, 1], not the sentinel text). nil when the value carries neither
    # list marker, so a plain string stays a string.
    def typed_member_list(value : String) : JSON::Any?
      if members = Krikri.list_param_members(value)
        return JSON::Any.new(members)
      end
      return nil unless value.includes?(Krikri::NON_STRING_MEMBER_PREFIX)
      members = value.split(',').map do |part|
        native = Krikri.non_string_member_scalar(part) || Krikri.non_string_scalar(part)
        native || typed_value(part)
      end
      JSON::Any.new(members)
    end

    def typed_value(value : String) : JSON::Any
      stripped = value.strip
      if stripped.starts_with?('{') || stripped.starts_with?('[')
        # A whole-value `{{ list_var }}`/`{{ dict_var }}` container arg
        # arrives as the double-quoted JSON the wire serialized it to
        # (see substitute_task_params's whole-single-span comment) - a
        # Ansible module arg keeps the referenced value's native
        # type for a whole-span template (live-verified vs
        # ansible-playbook 2.19.11: `apt: name: "{{ pkg_list }}"` with a
        # real list var looks up the clean elements), so parse it back
        # into a real container here the same way. ONLY valid JSON,
        # though - never a Python-repr repair pass: a value that merely
        # LOOKS like a container is a plain STRING in ansible-core
        # (live-verified, see apt.cr's parse_package_names).
        # BigJson, not JSON.parse: a container holding an integer wider
        # than Int64 must keep it (as a bigint marker) instead of the
        # whole parse raising and the whole arg degrading to a string.
        parsed = begin
          Krikri::BigJson.parse(stripped)
        rescue JSON::ParseException
          nil
        end
        return parsed if parsed
      end
      return JSON::Any.new(true) if stripped == "true" || stripped == "True"
      return JSON::Any.new(false) if stripped == "false" || stripped == "False"
      return JSON::Any.new(nil) if stripped == "None" || stripped == "null"
      if int = stripped.to_i64?
        return JSON::Any.new(int)
      end
      # A BIGINT_SENTINEL_PREFIX-marked wide int (a whole-span
      # `{{ big_var }}` arg the executor re-marked - see
      # bigint_typed_param_text) falls through to the string branch below
      # and ships AS the marked string: build_module_args and the action
      # payload serialize through Krikri.wire_json, so the
      # module/plugin receives a bare Python int the way Ansible passes
      # its own. There is deliberately NO bare-digits rule here: the
      # substituted text of a wide-int span and a LITERAL wide-digit
      # string param are the same bytes on this wire, and ansible-core
      # keeps the literal a str - only the marker (provenance the
      # executor carries) may promote to an int.
      JSON::Any.new(value)
    end

    # The `ansible/module_utils` bundle a new-style module's
    # `from ansible.module_utils.basic import AnsibleModule` import needs.
    # Ansible never relies on ansible-core being installed on the
    # target - its AnsiballZ wrapper bundles module_utils INTO the
    # payload it ships. This engine runs the raw module script instead,
    # so write_module_utils_bundle stages this shim (plus the other
    # module_utils shims below) next to it in the work dir.
    BASIC_PY_SHIM = <<-PYTHON
      import ast
      import collections.abc
      import json
      import os
      import platform
      import shlex
      import subprocess
      import sys
      import tempfile


      # Real basic.py ships this helper beside AnsibleModule, and
      # role-private modules import both names in one line
      # (linux-system-roles.selinux's library/selinux_modules_facts.py,
      # issue #557). Verbatim from ansible-core 2.19's basic.py so the
      # composed text matches real's [ERROR] block.
      def missing_required_lib(library, reason=None, url=None):
          hostname = platform.node()
          msg = "Failed to import the required Python library (%s) on %s's Python %s." % (library, hostname, sys.executable)
          if reason:
              msg += " This is required %s." % reason
          if url:
              msg += " See %s for more info." % url
          msg += (" Please read the module documentation and install it in the appropriate location."
                  " If the required library is installed, but Ansible is using the wrong Python interpreter,"
                  " please consult the documentation on ansible_python_interpreter")
          return msg


      # Real basic.py re-exports env_fallback from common.parameters beside
      # AnsibleModule, and modules import both names in one line to declare
      # argument-spec fallbacks (fallback=(env_fallback, ['MY_REGION'])) -
      # custom modules that declare env-var fallbacks the way the Ansible
      # docs teach fail at this very import otherwise (issue #752).
      class AnsibleFallbackNotFound(Exception):
          pass

      # common/validation.py's boolean() accepts this set (the same table
      # the engine's own argspec validator uses). A bool-typed param that
      # fails conversion reports the whole enumeration in real's message,
      # so the shim ships the table verbatim rather than its old short
      # 'not a valid boolean' wording (issue #2710).
      BOOLEANS_TRUE = frozenset(('y', 'yes', 'on', '1', 'true', 't', 1, 1.0, True))
      BOOLEANS_FALSE = frozenset(('n', 'no', 'off', '0', 'false', 'f', 0, 0.0, False))
      BOOLEANS = BOOLEANS_TRUE.union(BOOLEANS_FALSE)

      def _boolean(value, strict=True):
          if isinstance(value, bool):
              return value

          normalized_value = value

          if isinstance(value, (str, bytes)):
              if isinstance(value, bytes):
                  value = value.decode('utf-8', 'surrogate_or_strict')
              normalized_value = value.lower().strip()

          if not isinstance(normalized_value, collections.abc.Hashable):
              normalized_value = None

          if normalized_value in BOOLEANS_TRUE:
              return True
          elif normalized_value in BOOLEANS_FALSE or not strict:
              return False

          raise TypeError("The value '%s' is not a valid boolean. Valid booleans include: %s"
                          % (value, ', '.join(repr(i) for i in BOOLEANS)))

      def _dict_value(value):
          if isinstance(value, dict):
              return value

          if isinstance(value, str):
              if value.startswith("{"):
                  try:
                      parsed = json.loads(value)
                  except Exception:
                      try:
                          parsed = ast.literal_eval(value)
                      except Exception:
                          raise TypeError('unable to evaluate string as dictionary')
                      if not isinstance(parsed, dict):
                          raise TypeError('unable to evaluate string as dictionary')
                  return parsed
              elif '=' in value:
                  fields = []
                  field_buffer = []
                  in_quote = False
                  in_escape = False
                  for c in value.strip():
                      if in_escape:
                          field_buffer.append(c)
                          in_escape = False
                      elif c == chr(92):
                          in_escape = True
                      elif not in_quote and (c == chr(39) or c == chr(34)):
                          in_quote = c
                      elif in_quote and in_quote == c:
                          in_quote = False
                      elif not in_quote and c in (',', ' '):
                          field = ''.join(field_buffer)
                          if field:
                              fields.append(field)
                          field_buffer = []
                      else:
                          field_buffer.append(c)
                  field = ''.join(field_buffer)
                  if field:
                      fields.append(field)
                  try:
                      return dict(x.split('=', 1) for x in fields)
                  except ValueError:
                      raise TypeError('unable to evaluate string in the "key=value" format as dictionary')
              else:
                  raise TypeError('dictionary requested, could not parse JSON or key=value')

          raise TypeError('%s cannot be converted to a dict' % type(value))

      def env_fallback(*args, **kwargs):
          """Load value from environment variable"""

          for arg in args:
              if arg in os.environ:
                  return os.environ[arg]
          raise AnsibleFallbackNotFound

      # basic.py's FILE_COMMON_ARGUMENTS: add_file_common_args=True merges
      # these into the spec before validation, so a module using it accepts
      # owner/mode/... from the task instead of now failing them as unknown
      # parameters (issue #2710).
      FILE_COMMON_ARGUMENTS = dict(
          mode=dict(type='raw'),
          owner=dict(type='str'),
          group=dict(type='str'),
          seuser=dict(type='str'),
          serole=dict(type='str'),
          selevel=dict(type='str'),
          setype=dict(type='str'),
          attributes=dict(type='str', aliases=['attr']),
          unsafe_writes=dict(type='bool', default=False, fallback=(env_fallback, ['ANSIBLE_UNSAFE_WRITES'])),
      )

      class AnsibleModule(object):
          def __init__(self, argument_spec=None, bypass_checks=False, no_log=False,
                       supports_check_mode=False, **kwargs):
              self.argument_spec = argument_spec or {}
              if kwargs.get('add_file_common_args'):
                  for key, common_spec in FILE_COMMON_ARGUMENTS.items():
                      if key not in self.argument_spec:
                          self.argument_spec[key] = common_spec
              self.supports_check_mode = supports_check_mode
              self._warnings = []
              # The deprecations the module's own imports and code recorded,
              # in real's wire shape plus the console text Display formats
              # from each (see WARNINGS_PY_SHIM).
              self._deprecations = []
              self._deprecation_console_texts = []
              self.tmpdir = tempfile.gettempdir()
              self.check_mode = False
              self.params = {}
              self._name = os.path.splitext(os.path.basename(sys.argv[0]))[0]
              raw_args = self._read_args()
              # Real PASS_VARS takes `module_name` from `_ansible_module_name`
              # and deletes it from params before validation; the name is the
              # one AnsibleModule's own fail_json messages print (issue #2710).
              module_name = raw_args.pop('_ansible_module_name', None)
              if module_name:
                  self._name = module_name
              self.check_mode = bool(
                  raw_args.pop('_ansible_check_mode', False)
                  or os.environ.get('ANSIBLE_CHECK_MODE') == '1')
              # Real 2.21's action layer passes the INJECT_INVOCATION config
              # resolution with every module run and _return_formatted
              # injects or pops `invocation` off it (basic.py:
              # "_ansible_inject_invocation"); the shim mirrors that
              # instead of the pre-2.21 always-inject.
              self._inject_invocation = bool(raw_args.pop('_ansible_inject_invocation', False))
              # Real basic.py's PASS_VARS always exposes `_diff` (from
              # `_ansible_diff`, default False) on the instance, for
              # wrappers like amazon.aws' AnsibleAWSModule that copy it
              # (issue #955).
              self._diff = bool(raw_args.pop('_ansible_diff', False))
              # Real basic.py's PASS_VARS always exposes `_verbosity`
              # (from `_ansible_verbosity`, default 0) on the instance -
              # assigned raw, 'verbosity' is not in PASS_BOOLS (issue
              # #1108).
              self._verbosity = raw_args.pop('_ansible_verbosity', 0)
              self._apply_argument_spec(raw_args)
              # Real basic.py closes __init__ with this same gate
              # (basic.py: "if self.check_mode and not
              # self.supports_check_mode: self.exit_json(skipped=True, ...)"),
              # placed AFTER argument validation: a module that never
              # declared supports_check_mode must never reach its own
              # body under --check (issue #693).
              if self.check_mode and not self.supports_check_mode:
                  self.exit_json(skipped=True, msg='remote module (%s) does not support check mode' % self._name)

          def _read_args(self):
              env_args = os.environ.get('ANSIBLE_MODULE_ARGS')
              if env_args:
                  try:
                      return json.loads(env_args)
                  except ValueError:
                      self.fail_json(msg='ANSIBLE_MODULE_ARGS env var is not valid JSON')
              raw = ''
              try:
                  if not sys.stdin.isatty():
                      raw = sys.stdin.read()
              except Exception:
                  raw = ''
              raw = raw.strip()
              if not raw:
                  return {}
              try:
                  parsed = json.loads(raw)
              except ValueError:
                  self.fail_json(msg='Failed to decode JSON module parameters.')
              if isinstance(parsed, dict) and 'ANSIBLE_MODULE_ARGS' in parsed:
                  parsed = parsed['ANSIBLE_MODULE_ARGS']
              if not isinstance(parsed, dict):
                  self.fail_json(msg='Module parameters must be a JSON object.')
              return parsed

          def _cast(self, name, value, spec):
              # The inner TypeError texts are ansible-core common/validation.py's
              # own - _apply_argument_spec wraps them in real's "argument '%s' is
              # of type ... and we were unable to convert" header, so a bad typed
              # parameter fails with the same message real's own basic.py prints
              # (issue #2710).
              kind = spec.get('type', 'str')
              if kind == 'bool':
                  if isinstance(value, bool):
                      return value
                  if isinstance(value, (str, int, float)):
                      return _boolean(value)
                  raise TypeError('%s cannot be converted to a bool' % type(value))
              if kind == 'int':
                  # Real check_type_int: Decimal() accepts the same int-like
                  # strings (including '1.0' and exponents) but rejects a
                  # significant fractional part.
                  if isinstance(value, int):
                      return value
                  try:
                      from decimal import Decimal
                      decimal_value = Decimal(value)
                      if decimal_value != int(decimal_value):
                          raise ValueError('Significant decimal part found')
                      return int(decimal_value)
                  except Exception:
                      raise TypeError('"%r" cannot be converted to an int' % (value,))
              if kind == 'float':
                  if isinstance(value, float):
                      return value
                  try:
                      return float(value)
                  except (TypeError, ValueError):
                      raise TypeError('%s cannot be converted to a float' % type(value))
              if kind == 'dict':
                  return _dict_value(value)
              if kind == 'json':
                  # Real check_type_jsonarg: strings pass through stripped,
                  # containers serialize, anything else fails.
                  if isinstance(value, (str, bytes)):
                      return value.strip()
                  if isinstance(value, (list, tuple, dict)):
                      return json.dumps(value)
                  raise TypeError('%s cannot be converted to a json string' % type(value))
              if kind == 'list':
                  if isinstance(value, list):
                      return value
                  if isinstance(value, str):
                      return value.split(',')
                  if isinstance(value, (int, float)):
                      return [str(value)]
                  raise TypeError('%s cannot be converted to a list' % type(value))
              if kind == 'path':
                  if isinstance(value, str):
                      text = value
                  elif value is None:
                      text = ''
                  elif isinstance(value, bytes):
                      text = value.decode('utf-8', 'surrogateescape')
                  else:
                      text = str(value)
                  return os.path.expanduser(os.path.expandvars(text))
              # Real check_type_str (common/validation.py): a str passes
              # through unchanged, None becomes '' ("approximate pre-2.19
              # templating None->empty str equivalency"), and anything else
              # - a real int included, which is exactly what a wide-int
              # param arrives as after the args' bigint marker unquoting -
              # is to_native()'d into its str(). Returning the value
              # 'raw' deliberately falls through to the unchanged value -
              # real's raw type never converts.
              if kind == 'str':
                  if isinstance(value, str):
                      return value
                  if value is None:
                      return ''
                  if isinstance(value, bytes):
                      try:
                          return value.decode('utf-8')
                      except UnicodeDecodeError:
                          return value.decode('utf-8', 'surrogateescape')
                  return str(value)
              return value

          def _apply_argument_spec(self, raw_args):
              legal_inputs = set()
              alias_names = []
              for key, spec in self.argument_spec.items():
                  legal_inputs.add(key)
                  for alias in spec.get('aliases', []) or []:
                      legal_inputs.add(alias)
                      alias_names.append(alias)
                      if alias in raw_args and key not in raw_args:
                          raw_args[key] = raw_args[alias]
              # Real validates args through ModuleArgumentSpecValidator,
              # which runs set_fallbacks (common/parameters.py) BEFORE
              # _set_defaults: a param the caller did not pass gets its
              # fallback strategy's value (env_fallback reads the named
              # env vars), a not-found fallback leaves the param to the
              # default/None path, and an explicitly passed value never
              # consults the fallback at all - so basic.py's own
              # unsafe_writes takes ANSIBLE_UNSAFE_WRITES over its
              # default=False only when the env var is set (issue #752).
              for key, spec in self.argument_spec.items():
                  if key in raw_args or 'fallback' not in spec:
                      continue
                  fallback = spec['fallback']
                  if not fallback:
                      continue
                  fallback_args = []
                  fallback_kwargs = {}
                  for item in fallback[1:]:
                      if isinstance(item, dict):
                          fallback_kwargs = item
                      else:
                          fallback_args = item
                  try:
                      fallback_value = fallback[0](*fallback_args, **fallback_kwargs)
                  except AnsibleFallbackNotFound:
                      continue
                  raw_args[key] = fallback_value
              # Real's validator materializes a non-None spec default BEFORE
              # check_required_arguments (parameters.py's _set_defaults with
              # set_default=False), so a required param that carries a default
              # is never reported missing.
              for key, spec in self.argument_spec.items():
                  if key not in raw_args and spec.get('default') is not None:
                      raw_args[key] = spec['default']
              missing = [key for key, spec in self.argument_spec.items()
                         if spec.get('required') and key not in raw_args]
              if missing:
                  self.fail_json(msg='missing required arguments: %s'
                                 % ', '.join(sorted(missing)))
              for key, spec in self.argument_spec.items():
                  if key not in raw_args:
                      continue
                  value = raw_args[key]
                  # Real _validate_argument_types leaves an explicit null alone
                  # for a non-required param that has no default.
                  if value is None and not spec.get('required') and spec.get('default') is None:
                      self.params[key] = None
                      continue
                  try:
                      value = self._cast(key, value, spec)
                  except TypeError as e:
                      self.fail_json(msg="argument '%s' is of type %s and we were unable to convert to %s: %s"
                                     % (key, type(raw_args[key]).__name__, spec.get('type') or 'str', e))
                  # Real _validate_elements wraps each element failure as
                  # "Elements value for option ...", not with the outer
                  # option's list type, because check_type_list runs the
                  # element checker outside _validate_argument_types' try.
                  if spec.get('type') == 'list' and spec.get('elements'):
                      element_type = spec['elements']
                      element_spec = {'type': element_type}
                      converted_elements = []
                      for element in value:
                          try:
                              converted_elements.append(self._cast(key, element, element_spec))
                          except TypeError as e:
                              self.fail_json(msg="Elements value for option '%s' is of type %s and we were unable to convert to %s: %s"
                                             % (key, type(element).__name__, element_type, e))
                      value = converted_elements
                  self.params[key] = value
              # Real _validate_argument_values runs after type coercion, over
              # defaults already materialized and before absent params become
              # None, so a list value gets the one-or-more wording and a scalar
              # the one-of wording (issue #2710).
              for key, spec in self.argument_spec.items():
                  choices = spec.get('choices')
                  if choices is None or key not in self.params:
                      continue
                  value = self.params[key]
                  if isinstance(value, list):
                      diff = [item for item in value if item not in choices]
                      if diff:
                          self.fail_json(msg='value of %s must be one or more of: %s. Got no match for: %s'
                                         % (key, ', '.join(str(c) for c in choices),
                                            ', '.join(str(d) for d in diff)))
                  elif value not in choices:
                      # PyYAML turns a bare yes/no into bools; real converts an
                      # unambiguous 'True'/'False' back before rejecting it.
                      if value == 'False':
                          overlap = BOOLEANS_FALSE.intersection(choices)
                          if len(overlap) == 1:
                              (value,) = overlap
                      if value == 'True':
                          overlap = BOOLEANS_TRUE.intersection(choices)
                          if len(overlap) == 1:
                              (value,) = overlap
                      if value not in choices:
                          self.fail_json(msg='value of %s must be one of: %s, got: %s'
                                         % (key, ', '.join(str(c) for c in choices), value))
                      self.params[key] = value
              # Real keeps an alias key in params beside the canonical one it
              # filled in, and appends every absent spec key as None after
              # validation.
              for key, spec in self.argument_spec.items():
                  for alias in spec.get('aliases', []) or []:
                      if alias in raw_args and alias not in self.params:
                          self.params[alias] = raw_args[alias]
                  if key not in self.params and key not in raw_args:
                      self.params[key] = None
              # Real's ArgumentSpecValidator runs _validate_sub_spec after the
              # outer spec, recursively enforcing options on dict and
              # list/elements=dict parameters (unsupported keys, required,
              # types/elements, choices and deeper nesting).
              unsupported_entries = [(k, sorted(self.argument_spec.keys()), sorted(alias_names))
                                     for k in sorted(k for k in raw_args
                                                     if not k.startswith('_ansible_') and
                                                     not k.startswith('__krikri_') and
                                                     not k.startswith('_krikri_') and
                                                     k not in legal_inputs)]
              self._validate_sub_spec(self.argument_spec, self.params,
                                      options_context=[], unsupported=unsupported_entries)
              # Real appends its UnsupportedError after every other validation
              # error, and only basic.py looks at errors[0] - so a missing
              # required or badly typed value wins over an unknown key, and the
              # unknown-key message prints last (basic.py's
              # "Unsupported parameters for (<name>) module: <sorted keys>.
              #  Supported parameters include: <sorted spec>[ (<aliases>)]").
              if unsupported_entries:
                  names = sorted('.'.join(entry[0]) if isinstance(entry[0], tuple) else entry[0]
                                 for entry in unsupported_entries)
                  _, supported_keys, supported_aliases = unsupported_entries[-1]
                  supported = ', '.join(supported_keys)
                  if supported_aliases:
                      supported += ' (%s)' % ', '.join(supported_aliases)
                  self.fail_json(msg='Unsupported parameters for (%s) module: %s. Supported parameters include: %s.'
                                 % (self._name, ', '.join(names), supported))

          def _apply_fallbacks(self, spec, params):
              for key, param_spec in spec.items():
                  if key in params or 'fallback' not in param_spec:
                      continue
                  fallback = param_spec['fallback']
                  if not fallback:
                      continue
                  fallback_args = []
                  fallback_kwargs = {}
                  for item in fallback[1:]:
                      if isinstance(item, dict):
                          fallback_kwargs = item
                      else:
                          fallback_args = item
                  try:
                      value = fallback[0](*fallback_args, **fallback_kwargs)
                  except AnsibleFallbackNotFound:
                      continue
                  params[key] = value

          def _apply_non_null_defaults(self, spec, params):
              for key, param_spec in spec.items():
                  if key not in params and param_spec.get('default') is not None:
                      params[key] = param_spec['default']

          def _validate_sub_spec(self, spec, parameters, options_context, unsupported):
              for param, param_spec in spec.items():
                  wanted = param_spec.get('type')
                  if wanted == 'dict' or (wanted == 'list' and param_spec.get('elements', '') == 'dict'):
                      sub_spec = param_spec.get('options')
                      if param_spec.get('apply_defaults', False):
                          if sub_spec is not None:
                              if parameters.get(param) is None:
                                  parameters[param] = {}
                          else:
                              continue
                      elif sub_spec is None or param not in parameters or parameters[param] is None:
                          continue
                      options_context.append(param)
                      value = parameters[param]
                      if not isinstance(value, collections.abc.Sequence) or isinstance(value, str):
                          elements = [value]
                      else:
                          elements = value
                      for sub_parameters in elements:
                          if not isinstance(sub_parameters, dict):
                              self.fail_json(msg="value of '%s' must be of type dict or list of dicts" % param)
                          self._validate_sub_parameters(sub_spec, sub_parameters,
                                                        options_context, unsupported)
                      options_context.pop()

          def _validate_sub_parameters(self, sub_spec, sub_parameters, options_context, unsupported):
              self._apply_fallbacks(sub_spec, sub_parameters)
              legal_inputs = set()
              alias_names = []
              for key, param_spec in sub_spec.items():
                  legal_inputs.add(key)
                  for alias in param_spec.get('aliases', []) or []:
                      legal_inputs.add(alias)
                      alias_names.append(alias)
                      if alias in sub_parameters and key not in sub_parameters:
                          sub_parameters[key] = sub_parameters[alias]
              for key in sub_parameters:
                  if key not in legal_inputs:
                      unsupported.append((tuple(options_context + [key]),
                                          sorted(sub_spec.keys()),
                                          sorted(alias_names)))
              self._apply_non_null_defaults(sub_spec, sub_parameters)
              missing = [key for key, param_spec in sub_spec.items()
                         if param_spec.get('required') and key not in sub_parameters]
              if missing:
                  self.fail_json(msg='missing required arguments: %s found in %s'
                                 % (', '.join(sorted(missing)), ' -> '.join(options_context)))
              for key, param_spec in sub_spec.items():
                  if key not in sub_parameters:
                      continue
                  value = sub_parameters[key]
                  if value is None and not param_spec.get('required') and param_spec.get('default') is None:
                      continue
                  original = value
                  try:
                      value = self._cast(key, value, param_spec)
                  except TypeError as e:
                      self.fail_json(msg="argument '%s' is of type %s found in '%s'. and we were unable to convert to %s: %s"
                                     % (key, type(original).__name__, ' -> '.join(options_context),
                                        param_spec.get('type') or 'str', e))
                  if param_spec.get('type') == 'list' and param_spec.get('elements'):
                      element_type = param_spec['elements']
                      element_spec = {'type': element_type}
                      converted_elements = []
                      for element in value:
                          try:
                              converted_elements.append(self._cast(key, element, element_spec))
                          except TypeError as e:
                              self.fail_json(msg="Elements value for option '%s' found in '%s' is of type %s and we were unable to convert to %s: %s"
                                             % (key, ' -> '.join(options_context),
                                                type(element).__name__, element_type, e))
                      value = converted_elements
                  sub_parameters[key] = value
              for key, param_spec in sub_spec.items():
                  choices = param_spec.get('choices')
                  if choices is None or key not in sub_parameters:
                      continue
                  value = sub_parameters[key]
                  if isinstance(value, list):
                      diff = [item for item in value if item not in choices]
                      if diff:
                          self.fail_json(msg='value of %s must be one or more of: %s. Got no match for: %s found in %s'
                                         % (key, ', '.join(str(c) for c in choices),
                                            ', '.join(str(d) for d in diff),
                                            ' -> '.join(options_context)))
                  elif value not in choices:
                      if value == 'False':
                          overlap = BOOLEANS_FALSE.intersection(choices)
                          if len(overlap) == 1:
                              (value,) = overlap
                      if value == 'True':
                          overlap = BOOLEANS_TRUE.intersection(choices)
                          if len(overlap) == 1:
                              (value,) = overlap
                      if value not in choices:
                          self.fail_json(msg='value of %s must be one of: %s, got: %s found in %s'
                                         % (key, ', '.join(str(c) for c in choices), value,
                                            ' -> '.join(options_context)))
                      sub_parameters[key] = value
              for key in sub_spec:
                  if key not in sub_parameters:
                      sub_parameters[key] = None
              self._validate_sub_spec(sub_spec, sub_parameters, options_context, unsupported)

          def _pull_global_warnings(self):
              try:
                  from ansible.module_utils.common.warnings import get_warning_messages
                  for text in get_warning_messages():
                      if str(text) not in self._warnings:
                          self._warnings.append(str(text))
              except Exception:
                  pass

          def _pull_global_deprecations(self):
              # Real _return_formatted ends with
              # `deprecations = get_deprecations(); if deprecations:
              #   kwargs['deprecations'] = deprecations` - the module's
              # collected deprecations ride the result, which is where
              # ansible's controller prints them from (and what a
              # registered result carries). The result entries carry the
              # serialized deprecator too, not just the public
              # deprecation_as_dict shape. The console text of each rides
              # the engine-internal marker the display prints before the
              # status line.
              try:
                  from ansible.module_utils.common.warnings import (
                      get_deprecation_result_entries, get_deprecation_console_texts)
                  self._deprecations = list(get_deprecation_result_entries())
                  self._deprecation_console_texts = list(get_deprecation_console_texts())
              except Exception:
                  pass

          def warn(self, message):
              text = str(message)
              if text not in self._warnings:
                  self._warnings.append(text)

          def deprecate(self, msg, version=None, date=None, collection_name=None, *, deprecator=None, help_text=None, obj=None):
              # Real AnsibleModule.deprecate records a structured
              # deprecation (the global warnings accumulator), never a
              # `DEPRECATED: ` entry in warnings. Route through the
              # common.warnings shim; if that import is unavailable (a
              # bare basic.py without the rest of the bundle), record
              # nothing rather than fabricate a warning.
              try:
                  from ansible.module_utils.common.warnings import deprecate as _global_deprecate
                  if deprecator is None and collection_name is None:
                      # Real get_best_deprecator resolves the calling
                      # module from its path (AnsibleModule.deprecate):
                      # a bare library/role module is ansible.legacy.<name>,
                      # an FQCN module is its own name. An explicit
                      # deprecator/collection_name passes through untouched.
                      _mod_name = self._name or ''
                      if _mod_name.count('.') >= 2:
                          deprecator = {'resolved_name': _mod_name, 'type': 'module'}
                      elif _mod_name:
                          deprecator = {'resolved_name': 'ansible.legacy.' + _mod_name.split('.')[-1], 'type': 'module'}
                      else:
                          deprecator = {'resolved_name': None, 'type': None}
                  _global_deprecate(msg, version=version, date=date,
                                    collection_name=collection_name,
                                    deprecator=deprecator, help_text=help_text)
              except Exception:
                  pass

          # Real basic.py logs to the systemd journal (when the target has
          # python-systemd) or syslog with the ident
          # 'ansible-<module_name>' at LOG_INFO; where neither is reachable
          # python's syslog module itself silently no-ops. The write never
          # fails the module, so a swallowed exception is the worst case.
          def log(self, msg, log_args=None):
              if isinstance(msg, bytes):
                  msg = msg.decode('utf-8', 'replace')
              try:
                  import syslog
                  syslog.openlog('ansible-%s' % self._name, 0, syslog.LOG_USER)
                  syslog.syslog(syslog.LOG_INFO, str(msg))
              except Exception:
                  pass

          def run_command(self, args, check_rc=False, cwd=None,
                          environ_update=None, **kwargs):
              # A string command is shlex.split (not str.split) in real
              # basic.py, so quoting survives; the split tokens are what
              # _clean_args re-quotes into the cmd: key of a failure.
              if isinstance(args, str):
                  argv = shlex.split(args)
              else:
                  argv = [str(a) for a in args]
              clean_args = ' '.join(shlex.quote(a) for a in argv)
              env = os.environ.copy()
              if environ_update:
                  env.update({k: str(v) for k, v in environ_update.items()})
              # Real basic.py runs with ignore_invalid_cwd=True: a cwd that
              # is not an existing directory is silently dropped (effectively
              # cwd=None) instead of killing Popen (issue #384).
              if cwd and os.path.isdir(cwd):
                  cwd = os.path.abspath(cwd)
              else:
                  cwd = None
              # Real Popen gets a bytes argv (to_bytes per element), so its
              # OSError text names the missing binary as b'rails' - the
              # exact spelling the composed error text must carry.
              b_args = [str(a).encode('utf-8', 'surrogateescape') for a in argv]
              try:
                  proc = subprocess.Popen(b_args, cwd=cwd, stdout=subprocess.PIPE,
                                          stderr=subprocess.PIPE, env=env)
              except OSError as ex:
                  self.fail_json(rc=ex.errno, stdout='', stderr='',
                                 msg='Error executing command.', cmd=clean_args,
                                 exception=ex)
              except Exception as ex:
                  self.fail_json(rc=257, stdout='', stderr='',
                                 msg='Error executing command.', cmd=clean_args,
                                 exception=ex)
              out, err = proc.communicate()
              rc = proc.returncode
              if check_rc and rc != 0:
                  self.fail_json(msg='Command failed with rc %d: %s'
                                 % (rc, err.decode('utf-8', 'replace')))
              return (rc, out.decode('utf-8', 'replace'),
                      err.decode('utf-8', 'replace'))

          # Mirrors real basic.py's AnsibleModule.get_bin_path
          # (delegate to module_utils.common.process.get_bin_path):
          # absolute paths pass through, then opt_dirs, then PATH. Not
          # found + required fails via fail_json like real basic.py;
          # not required raises ValueError for the caller to catch.
          def get_bin_path(self, arg, required=False, opt_dirs=None):
              paths = []
              if os.path.isabs(arg):
                  paths.append(arg)
              for d in (opt_dirs or []):
                  paths.append(d)
              paths.extend(os.environ.get('PATH', os.defpath).split(os.pathsep))
              for d in paths:
                  candidate = os.path.join(d, arg)
                  if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
                      return candidate
              msg = ('Failed to find required executable "%s" in paths: %s'
                     % (arg, ':'.join(paths)))
              if required:
                  self.fail_json(msg=msg)
              raise ValueError(msg)

          def _return_formatted(self, kwargs, failed=False, msg=None):
              # Real _return_formatted (2.21) injects `invocation` only
              # when the action layer passed `_ansible_inject_invocation`,
              # and pops it otherwise - before the derived *_lines and
              # warnings keys are added, so `invocation` sits before
              # those in the dumped dict when present. Real
              # _return_formatted also adds the <key>_lines companions
              # for stdout/stderr whenever those keys exist (empty list
              # for an empty string), and appends failed/msg after the
              # caller's kwargs.
              #
              # Passing `warnings` / `deprecations` to exit_json/fail_json
              # itself deprecates them (2.23 removal), then folds their
              # items through warn()/deprecate() so the result carries the
              # normalized full entries (msg, collection_name, version|date,
              # deprecator) and the collected warnings list, exactly as
              # basic.py's _return_formatted does.
              had_warnings_kwarg = 'warnings' in kwargs
              if had_warnings_kwarg:
                  self.deprecate(
                      msg='Passing `warnings` to `exit_json` or `fail_json` is deprecated.',
                      version='2.23',
                      deprecator={'resolved_name': 'ansible.builtin', 'type': None},
                      help_text='Use `AnsibleModule.warn` instead.',
                  )
                  passed_warnings = kwargs['warnings']
                  if isinstance(passed_warnings, list):
                      for w in passed_warnings:
                          self.warn(w)
                  else:
                      self.warn(passed_warnings)
              self._pull_global_warnings()
              if self._warnings:
                  kwargs['warnings'] = list(self._warnings)
              elif had_warnings_kwarg:
                  kwargs['warnings'] = []

              if 'deprecations' in kwargs:
                  self.deprecate(
                      msg='Passing `deprecations` to `exit_json` or `fail_json` is deprecated.',
                      version='2.23',
                      deprecator={'resolved_name': 'ansible.builtin', 'type': None},
                      help_text='Use `AnsibleModule.deprecate` instead.',
                  )
                  passed_deprecations = kwargs['deprecations']
                  if isinstance(passed_deprecations, list):
                      for d in passed_deprecations:
                          if isinstance(d, (collections.abc.KeysView, collections.abc.Sequence)) and len(d) == 2:
                              self.deprecate(msg=d[0], version=d[1])
                          elif isinstance(d, collections.abc.Mapping):
                              self.deprecate(
                                  msg=d['msg'],
                                  version=d.get('version'),
                                  date=d.get('date'),
                                  collection_name=d.get('collection_name'),
                              )
                          else:
                              self.deprecate(msg=d)
                  else:
                      self.deprecate(msg=passed_deprecations)

              self._pull_global_deprecations()
              result = dict(kwargs)
              if self._inject_invocation:
                  if 'invocation' not in result:
                      result['invocation'] = {'module_args': self.params}
              else:
                  result.pop('invocation', None)
              if 'stdout' in result:
                  result['stdout_lines'] = str(result['stdout']).splitlines()
              if 'stderr' in result:
                  result['stderr_lines'] = str(result['stderr']).splitlines()
              if failed:
                  result['failed'] = True
                  result['msg'] = msg
              else:
                  result.setdefault('changed', False)
              if self._warnings:
                  result['warnings'] = list(self._warnings)
              elif had_warnings_kwarg:
                  result['warnings'] = []
              if self._deprecations:
                  result['deprecations'] = self._deprecations
                  result['_ansible_core_deprecations'] = self._deprecation_console_texts
              return result

          def exit_json(self, **kwargs):
              result = self._return_formatted(kwargs)
              sys.stdout.write(json.dumps(result) + '\\n')
              sys.exit(0)

          def fail_json(self, msg='Module failed', **kwargs):
              # Real fail_json accepts an exception kwarg (run_command's
              # Popen OSError, issue #384): ansible-core 2.19 composes the
              # task error header as "<msg>: <exception str>" from the
              # ErrorSummary chain while the dumped result keeps the bare
              # msg and drops the exception key entirely. The exception str
              # rides the internal _ansible_error_exception key instead -
              # the py_module runner forwards _ansible_* keys and the
              # controller composes from it without ever dumping it.
              exception = kwargs.pop('exception', None)
              result = self._return_formatted(kwargs, failed=True, msg=msg)
              # Only a real exception object builds an ErrorSummary chain in
              # real fail_json; a plain-string traceback is just hidden
              # (issue #557) and must not reach the error header.
              if isinstance(exception, BaseException):
                  result['_ansible_error_exception'] = str(exception)
              sys.stdout.write(json.dumps(result) + '\\n')
              sys.exit(1)
      PYTHON

    # Writes the shim bundle above into *work_dir* as a
    # ansible/module_utils package tree. The module script itself sits in
    # work_dir too, and Python puts the script's own directory first on
    # sys.path - so the shim shadows any installed ansible-core exactly
    # when it's written. Written for EVERY new-style python module run
    # (see py_module.cr), mirroring real's AnsiballZ payload, which
    # bundles the controller's module_utils (issue #915).
    def self.write_module_utils_bundle(work_dir : String) : Nil
      # Every shim file the bundle stages, relative to work_dir.
      shims = {
        "ansible/module_utils/basic.py"                       => BASIC_PY_SHIM,
        "ansible/module_utils/distro.py"                      => DISTRO_PY_SHIM,
        "ansible/module_utils/_text.py"                       => TEXT_PY_SHIM,
        "ansible/module_utils/urls.py"                        => URLS_PY_SHIM,
        "ansible/module_utils/six/__init__.py"                => SIX_PY_SHIM,
        "ansible/module_utils/common/text/converters.py"      => CONVERTERS_PY_SHIM,
        "ansible/module_utils/common/dict_transformations.py" => DICT_TRANSFORMATIONS_PY_SHIM,
        "ansible/module_utils/common/warnings.py"             => WARNINGS_PY_SHIM,
        "ansible/module_utils/common/_collections_compat.py"  => COLLECTIONS_COMPAT_PY_SHIM,
        "ansible/module_utils/parsing/convert_bool.py"        => CONVERT_BOOL_PY_SHIM,
        "ansible/module_utils/ansible_release.py"             => ANSIBLE_RELEASE_PY_SHIM,
        "ansible/__init__.py"                                 => "",
        "ansible/module_utils/__init__.py"                    => "",
        "ansible/module_utils/common/__init__.py"             => "",
        "ansible/module_utils/common/text/__init__.py"        => "",
        "ansible/module_utils/parsing/__init__.py"            => "",
      }
      shims.each do |rel_path, body|
        dest = File.join(work_dir, rel_path)
        Dir.mkdir_p(File.dirname(dest))
        File.write(dest, body)
      end
    end

    # ansible-core vendors the python-distro project inside module_utils
    # (`ansible/module_utils/distro/`) and ships it in every module
    # payload, so role-private modules detect the target distribution
    # without python3-distro installed. The shim covers python-distro's
    # documented surface over the same files upstream reads -
    # /etc/os-release, then /usr/lib/os-release, then /etc/lsb-release -
    # including the `linux_distribution(full_distribution_name=...)`
    # compatibility tuple. The shim always wins over the target's own
    # ansible-core (issue #915).
    DISTRO_PY_SHIM = <<-PYTHON
      def _os_release():
          for path in ("/etc/os-release", "/usr/lib/os-release"):
              try:
                  with open(path, "r", encoding="utf-8", errors="replace") as fh:
                      data = {}
                      for line in fh:
                          line = line.strip()
                          if not line or line.startswith("#") or "=" not in line:
                              continue
                          key, _, value = line.partition("=")
                          value = value.strip()
                          if len(value) >= 2 and value[0] == value[-1] and value[0] in ('"', "'"):
                              value = value[1:-1]
                          data[key.strip()] = value
                      return data
              except OSError:
                  continue
          return {}


      def _lsb_release():
          try:
              with open("/etc/lsb-release", "r", encoding="utf-8", errors="replace") as fh:
                  data = {}
                  for line in fh:
                      line = line.strip()
                      if not line or line.startswith("#") or "=" not in line:
                          continue
                      key, _, value = line.partition("=")
                      data[key.strip()] = value.strip()
                  return data
          except OSError:
              return {}


      def id():
          return _os_release().get("ID", "").lower()


      def name(pretty=False):
          info = _os_release()
          if pretty:
              return info.get("PRETTY_NAME", "") or info.get("NAME", "")
          return info.get("NAME", "")


      def version(best=False):
          info = _os_release()
          version_id = info.get("VERSION_ID", "")
          if version_id:
              return version_id
          version_text = info.get("VERSION", "")
          if version_text:
              text = version_text.split("(", 1)[0].strip()
              return text.split(" ")[0] if text else ""
          return ""


      def codename():
          info = _os_release()
          result = info.get("VERSION_CODENAME", "")
          if not result:
              result = _lsb_release().get("DISTRIB_CODENAME", "")
          if not result:
              version_text = info.get("VERSION", "")
              if "(" in version_text and ")" in version_text:
                  result = version_text.split("(", 1)[1].split(")", 1)[0].strip()
          return result


      def like():
          return _os_release().get("ID_LIKE", "")


      def version_parts(best=False):
          text = version(best)
          parts = (text.split(".") + ["", "", ""])[:3]
          return tuple(parts)


      def major_version(best=False):
          return version_parts(best)[0]


      def minor_version(best=False):
          return version_parts(best)[1]


      def build_number(best=False):
          return version_parts(best)[2]


      def linux_distribution(full_distribution_name=True):
          # Upstream python-distro's compat shim calls name() WITHOUT
          # pretty=True here, so the full name is os-release NAME
          # ("Ubuntu"), not PRETTY_NAME ("Ubuntu 22.04.4 LTS").
          distro_name = name() if full_distribution_name else id()
          return (distro_name, version(), codename())


      def info(best=False):
          return {
              "id": id(),
              "version": version(best),
              "like": like(),
              "codename": codename(),
          }


      def os_release_attr(attribute):
          return _os_release().get(attribute, "")


      def lsb_release_attr(attribute):
          return _lsb_release().get(attribute, "")


      def best_version():
          return version(best=True)


      def main():
          pass
      PYTHON

    # The `ansible/module_utils/_text` helpers a new-style module can
    # import DIRECTLY alongside basic. Only the
    # to_bytes/to_text/to_native surface modules actually import; the
    # error-handler spellings real _text.py maps (surrogate_or_strict
    # et al) become surrogateescape on py3 like the real code.
    #
    # ansible-core 2.21 serves `_text` as a shim whose module-level
    # __getattr__ deprecates each imported name on first access, so a
    # module importing from this path prints one [DEPRECATION WARNING]
    # per name. This file reproduces that: the implementations sit
    # behind __getattr__, which records the same deprecation the real
    # ansible/module_utils/_text.py does (msg + version "2.24" +
    # help_text) and only then hands the helper out, so an unknown name
    # still raises AttributeError like real and each name deprecates
    # once (issue #1000).
    TEXT_PY_SHIM = <<-PYTHON
      def _to_bytes(value, errors='surrogate_or_strict', encoding='utf-8'):
          if isinstance(value, bytes):
              return value
          if errors in ('surrogate_or_strict', 'surrogate_or_replace',
                        'surrogate_or_xmltext', 'surrogate_then_replace'):
              errors = 'surrogateescape'
          try:
              return str(value).encode(encoding, errors)
          except (UnicodeEncodeError, LookupError):
              return str(value).encode(encoding, 'replace')

      def _to_text(value, errors='surrogate_or_strict', encoding='utf-8'):
          if isinstance(value, bytes):
              if errors in ('surrogate_or_strict', 'surrogate_or_replace',
                            'surrogate_or_xmltext', 'surrogate_then_replace'):
                  errors = 'surrogateescape'
              try:
                  return value.decode(encoding, errors)
              except (UnicodeDecodeError, LookupError):
                  return value.decode(encoding, 'replace')
          if isinstance(value, str):
              return value
          return str(value)

      def _to_native(value, errors='surrogate_or_strict', encoding='utf-8'):
          return _to_text(value, errors, encoding)

      def _to_basestring(value):
          return _to_text(value)

      _DEPRECATED_HELPERS = {
          'to_bytes': _to_bytes,
          'to_text': _to_text,
          'to_native': _to_native,
      }

      def __getattr__(importable_name):
          helper = _DEPRECATED_HELPERS.get(importable_name)
          if helper is None:
              if importable_name == 'to_basestring':
                  return _to_basestring
              raise AttributeError('module %r has no attribute %r'
                                   % (__name__, importable_name))
          from ansible.module_utils.common import warnings as _warnings
          _warnings.deprecate(
              msg='Importing %r from %r is deprecated.'
                  % (importable_name, __name__),
              version='2.24',
              deprecator={'resolved_name': 'ansible.builtin', 'type': None},
              help_text='Use ansible.module_utils.common.text.converters instead.',
          )
          return helper
      PYTHON

    # `ansible/module_utils/common/_collections_compat` - the
    # collections-ABC shim collection modules still import
    # MutableSequence and friends from. Real ships it and deprecates
    # the whole module on import; the re-exports and the module-level
    # deprecation are ansible-core 2.21's own (issue #1000).
    COLLECTIONS_COMPAT_PY_SHIM = <<-PYTHON
      from collections.abc import (
          MappingView,
          ItemsView,
          KeysView,
          ValuesView,
          Mapping, MutableMapping,
          Sequence, MutableSequence,
          Set, MutableSet,
          Container,
          Hashable,
          Sized,
          Callable,
          Iterable,
          Iterator,
      )

      from ansible.module_utils.common import warnings as _warnings

      _warnings.deprecate(
          msg='The `ansible.module_utils.common._collections_compat` module is deprecated.',
          help_text='Use `collections.abc` from the Python standard library instead.',
          version='2.24',
          deprecator={'resolved_name': 'ansible.builtin', 'type': None},
      )
      PYTHON

    # `ansible.module_utils.urls` - role-private modules fetch URLs with
    # `open_url` (issue #826). Only the open_url surface such modules
    # call is covered, over python's own urllib: the real call signature
    # and defaults (timeout=10, validate_certs=True), a .read() that
    # returns bytes like the real response, and 'urllib2' redirect
    # semantics that are urllib's own. Client certificates and
    # unix-socket transports stay uncovered.
    URLS_PY_SHIM = <<-PYTHON
      import urllib.request as _urllib_request
      import ssl as _ssl


      def open_url(url, data=None, headers=None, method=None, use_proxy=True,
                   force=False, timeout=10, validate_certs=True,
                   url_username=None, url_password=None, http_agent=None,
                   force_basic_auth=False, follow_redirects='urllib2',
                   client_cert=None, client_key=None, cookies=None,
                   unix_socket=None, ca_path=None, unredirected_headers=None,
                   **kwargs):
          req = _urllib_request.Request(url, data=data, headers=headers or {}, method=method)
          if http_agent:
              req.add_header('User-agent', http_agent)
          context = None
          if url.lower().startswith('https'):
              context = _ssl.create_default_context(cafile=ca_path)
              if not validate_certs:
                  context.check_hostname = False
                  context.verify_mode = _ssl.CERT_NONE
          return _urllib_request.urlopen(req, timeout=timeout, context=context)
      PYTHON

    # `ansible/module_utils/six` - ansible-core's own vendored copy of
    # the six compatibility library, bundled into every AnsiballZ
    # module payload (issue #903). Six ships as a PACKAGE
    # (`six/__init__.py`), because modules also import its `six.moves`
    # submodules. Python-3 targets are all this shim has to cover - the
    # py2 branches of six 1.16 are dead code there - but the public
    # surface is complete.
    SIX_PY_SHIM = <<-PYTHON
      """Vendored `six` (its Python 3 surface, six 1.16 API)."""

      import functools
      import importlib
      import importlib.util
      import io
      import operator
      import sys
      import types
      import unittest
      from collections import abc as _collections_abc

      __version__ = "1.16.0"
      __author__ = "Benjamin Peterson <benjamin@python.org>"

      PY2 = False
      PY3 = True
      PY34 = True
      PY35 = True
      PY36 = True
      PY37 = True
      PY38 = True
      PY39 = True

      string_types = (str,)
      integer_types = (int,)
      class_types = (type,)
      text_type = str
      binary_type = bytes
      MAXSIZE = sys.maxsize
      Iterator = _collections_abc.Iterator
      Iterable = _collections_abc.Iterable

      advance_iterator = next
      next = next
      callable = callable
      print_ = print
      wraps = functools.wraps


      def add_move(move):
          """Add an item to six.moves."""
          setattr(moves, move.name, move)


      def remove_move(name):
          try:
              delattr(moves, name)
          except AttributeError:
              raise AttributeError("no such move, %r" % (name,))


      def get_unbound_function(unbound):
          return unbound


      create_bound_method = types.MethodType


      def create_unbound_method(func, cls):
          return func


      def iterkeys(d, **kw):
          return iter(d.keys(**kw))


      def itervalues(d, **kw):
          return iter(d.values(**kw))


      def iteritems(d, **kw):
          return iter(d.items(**kw))


      def iterlists(d, **kw):
          return iter(d.lists(**kw))


      def keys(d, **kw):
          return d.keys(**kw)


      def values(d, **kw):
          return d.values(**kw)


      def items(d, **kw):
          return d.items(**kw)


      def lists(d, **kw):
          return d.lists(**kw)


      viewkeys = keys
      viewvalues = values
      viewitems = items
      viewlists = lists

      get_method_function = operator.attrgetter("__func__")
      get_method_self = operator.attrgetter("__self__")
      get_function_closure = operator.attrgetter("__closure__")
      get_function_code = operator.attrgetter("__code__")
      get_function_defaults = operator.attrgetter("__defaults__")
      get_function_globals = operator.attrgetter("__globals__")

      StringIO = io.StringIO
      BytesIO = io.BytesIO

      assertCountEqual = unittest.TestCase.assertCountEqual
      assertRaisesRegex = unittest.TestCase.assertRaisesRegex
      assertRegex = unittest.TestCase.assertRegex
      assertNotRegex = unittest.TestCase.assertNotRegex


      def b(s):
          return s.encode("latin-1")


      def u(s):
          return s


      def int2byte(i):
          return bytes((i,))


      def byte2int(bs):
          return bs[0]


      def indexbytes(buf, i):
          return buf[i]


      def iterbytes(buf):
          return iter(buf)


      def with_metaclass(meta, *bases):
          class metaclass(type):
              def __new__(cls, name, this_bases, d):
                  if sys.version_info[:2] >= (3, 7):
                      resolved_bases = types.resolve_bases(bases)
                      if resolved_bases is not bases:
                          d["__orig_bases__"] = bases
                  else:
                      resolved_bases = bases
                  return meta(name, resolved_bases, d)

              @classmethod
              def __prepare__(cls, name, this_bases):
                  return meta.__prepare__(name, bases)

          return type.__new__(metaclass, "temporary_class", (), {})


      def add_metaclass(metaclass):
          def wrapper(cls):
              orig_vars = cls.__dict__.copy()
              slots = orig_vars.get("__slots__")
              if slots is not None:
                  if isinstance(slots, str):
                      slots = [slots]
                  for slots_var in slots:
                      orig_vars.pop(slots_var)
              orig_vars.pop("__dict__", None)
              orig_vars.pop("__weakref__", None)
              if hasattr(cls, "__qualname__"):
                  orig_vars["__qualname__"] = cls.__qualname__
              return metaclass(cls.__name__, cls.__bases__, orig_vars)

          return wrapper


      def ensure_binary(s, encoding="utf-8", errors="strict"):
          if isinstance(s, binary_type):
              return s
          if isinstance(s, text_type):
              return s.encode(encoding, errors)
          raise TypeError("not expecting type '%s'" % type(s))


      def ensure_str(s, encoding="utf-8", errors="strict"):
          if not isinstance(s, (text_type, binary_type)):
              raise TypeError("not expecting type '%s'" % type(s))
          if isinstance(s, binary_type):
              s = s.decode(encoding, errors)
          return s


      def ensure_text(s, encoding="utf-8", errors="strict"):
          if isinstance(s, binary_type):
              return s.decode(encoding, errors)
          elif isinstance(s, text_type):
              return s
          else:
              raise TypeError("not expecting type '%s'" % type(s))


      def python_2_unicode_compatible(klass):
          return klass


      def reraise(tp, value, tb=None):
          try:
              if value is None:
                  value = tp()
              if value.__traceback__ is not tb:
                  raise value.with_traceback(tb)
              raise value
          finally:
              value = None
              tb = None


      def raise_from(value, from_value):
          raise value from from_value


      _MOVES = {
          "cStringIO": ("io", "StringIO"),
          "filter": ("builtins", "filter"),
          "filterfalse": ("itertools", "filterfalse"),
          "input": ("builtins", "input"),
          "intern": ("sys", "intern"),
          "map": ("builtins", "map"),
          "getcwd": ("os", "getcwd"),
          "getcwdb": ("os", "getcwdb"),
          "getoutput": ("subprocess", "getoutput"),
          "range": ("builtins", "range"),
          "reload_module": ("importlib", "reload"),
          "reduce": ("functools", "reduce"),
          "shlex_quote": ("shlex", "quote"),
          "StringIO": ("io", "StringIO"),
          "UserDict": ("collections", "UserDict"),
          "UserList": ("collections", "UserList"),
          "UserString": ("collections", "UserString"),
          "xrange": ("builtins", "range"),
          "zip": ("builtins", "zip"),
          "zip_longest": ("itertools", "zip_longest"),
          "builtins": ("builtins", None),
          "configparser": ("configparser", None),
          "collections_abc": ("collections.abc", None),
          "copyreg": ("copyreg", None),
          "dbm_gnu": ("dbm.gnu", None),
          "dbm_ndbm": ("dbm.ndbm", None),
          "_dummy_thread": ("_thread", None),
          "http_cookiejar": ("http.cookiejar", None),
          "http_cookies": ("http.cookies", None),
          "html_entities": ("html.entities", None),
          "html_parser": ("html.parser", None),
          "http_client": ("http.client", None),
          "email_mime_base": ("email.mime.base", None),
          "email_mime_image": ("email.mime.image", None),
          "email_mime_multipart": ("email.mime.multipart", None),
          "email_mime_nonmultipart": ("email.mime.nonmultipart", None),
          "email_mime_text": ("email.mime.text", None),
          "BaseHTTPServer": ("http.server", None),
          "CGIHTTPServer": ("http.server", None),
          "SimpleHTTPServer": ("http.server", None),
          "cPickle": ("pickle", None),
          "queue": ("queue", None),
          "reprlib": ("reprlib", None),
          "socketserver": ("socketserver", None),
          "_thread": ("_thread", None),
          "tkinter": ("tkinter", None),
          "tkinter_dialog": ("tkinter.dialog", None),
          "tkinter_filedialog": ("tkinter.filedialog", None),
          "tkinter_scrolledtext": ("tkinter.scrolledtext", None),
          "tkinter_simpledialog": ("tkinter.simpledialog", None),
          "tkinter_tix": ("tkinter.tix", None),
          "tkinter_ttk": ("tkinter.ttk", None),
          "tkinter_constants": ("tkinter.constants", None),
          "tkinter_dnd": ("tkinter.dnd", None),
          "tkinter_colorchooser": ("tkinter.colorchooser", None),
          "tkinter_commondialog": ("tkinter.commondialog", None),
          "tkinter_tkfiledialog": ("tkinter.filedialog", None),
          "tkinter_font": ("tkinter.font", None),
          "tkinter_messagebox": ("tkinter.messagebox", None),
          "tkinter_tksimpledialog": ("tkinter.simpledialog", None),
          "xmlrpc_client": ("xmlrpc.client", None),
          "xmlrpc_server": ("xmlrpc.server", None),
      }

      if sys.platform == "win32":
          _MOVES["winreg"] = ("winreg", None)

      _MOVES_PREFIX = __name__ + ".moves."


      class _AliasLoader:
          def __init__(self, module):
              self._module = module

          def create_module(self, spec):
              return self._module

          def exec_module(self, module):
              pass


      class _MovesFinder:
          @staticmethod
          def find_spec(fullname, path=None, target=None):
              if not fullname.startswith(_MOVES_PREFIX):
                  return None
              entry = _MOVES.get(fullname[len(_MOVES_PREFIX):])
              if entry is None or entry[1] is not None:
                  return None
              try:
                  module = importlib.import_module(entry[0])
              except ImportError:
                  return None
              return importlib.util.spec_from_loader(fullname, _AliasLoader(module))


      class _MovesModule(types.ModuleType):
          def __getattr__(self, name):
              entry = _MOVES.get(name)
              if entry is None:
                  raise AttributeError("module %r has no attribute %r" % (self.__name__, name))
              target = importlib.import_module(entry[0])
              return target if entry[1] is None else getattr(target, entry[1])


      moves = _MovesModule(_MOVES_PREFIX[:-1])
      moves.__path__ = []

      _urllib = types.ModuleType(_MOVES_PREFIX + "urllib")
      _urllib.__path__ = []
      for _suffix in ("parse", "error", "request", "response", "robotparser"):
          _real = importlib.import_module("urllib." + _suffix)
          setattr(_urllib, _suffix, _real)
          sys.modules[_MOVES_PREFIX + "urllib." + _suffix] = _real
          sys.modules[_MOVES_PREFIX + "urllib_" + _suffix] = _real
      setattr(moves, "urllib", _urllib)
      sys.modules[_MOVES_PREFIX + "urllib"] = _urllib
      sys.modules[_MOVES_PREFIX[:-1]] = moves
      sys.meta_path.append(_MovesFinder)
      PYTHON

    # In modern ansible-core the real text-conversion implementation
    # moved from `ansible.module_utils._text` to
    # `ansible.module_utils.common.text.converters` - `_text` remains
    # only as a deprecated re-export shim - and newer roles import the
    # new path directly. This file ships alongside _text.py,
    # self-contained rather than importing from it, since role code
    # may import either path (or both). Same to_bytes/to_text/to_native
    # surface and the same surrogateescape mapping of the Ansible
    # error-handler spellings as the _text shim above.
    CONVERTERS_PY_SHIM = <<-PYTHON
      def to_bytes(value, errors='surrogate_or_strict', encoding='utf-8'):
          if isinstance(value, bytes):
              return value
          if errors in ('surrogate_or_strict', 'surrogate_or_replace',
                        'surrogate_or_xmltext', 'surrogate_then_replace'):
              errors = 'surrogateescape'
          try:
              return str(value).encode(encoding, errors)
          except (UnicodeEncodeError, LookupError):
              return str(value).encode(encoding, 'replace')

      def to_text(value, errors='surrogate_or_strict', encoding='utf-8'):
          if isinstance(value, bytes):
              if errors in ('surrogate_or_strict', 'surrogate_or_replace',
                            'surrogate_or_xmltext', 'surrogate_then_replace'):
                  errors = 'surrogateescape'
              try:
                  return value.decode(encoding, errors)
              except (UnicodeDecodeError, LookupError):
                  return value.decode(encoding, 'replace')
          if isinstance(value, str):
              return value
          return str(value)

      def to_native(value, errors='surrogate_or_strict', encoding='utf-8'):
          return to_text(value, errors, encoding)

      def to_basestring(value):
          return to_text(value)
      PYTHON

    # The dict-conversion helpers ansible-core ships at
    # ansible/module_utils/common/dict_transformations - the
    # camel/snake dict converters most amazon.aws-style modules run
    # their facts through (issue #779). Adopted from ansible-core's own
    # file (same GPL-3.0 family) so the conversion semantics match
    # exactly rather than approximately.
    DICT_TRANSFORMATIONS_PY_SHIM = <<-PYTHON
      import re
      from collections.abc import MutableMapping
      from copy import deepcopy


      def camel_dict_to_snake_dict(camel_dict, reversible=False, ignore_list=()):
          def value_is_list(camel_list):
              checked_list = []
              for item in camel_list:
                  if isinstance(item, dict):
                      checked_list.append(camel_dict_to_snake_dict(item, reversible))
                  elif isinstance(item, list):
                      checked_list.append(value_is_list(item))
                  else:
                      checked_list.append(item)
              return checked_list

          snake_dict = {}
          for k, v in camel_dict.items():
              if isinstance(v, dict) and k not in ignore_list:
                  snake_dict[_camel_to_snake(k, reversible=reversible)] = camel_dict_to_snake_dict(v, reversible)
              elif isinstance(v, list) and k not in ignore_list:
                  snake_dict[_camel_to_snake(k, reversible=reversible)] = value_is_list(v)
              else:
                  snake_dict[_camel_to_snake(k, reversible=reversible)] = v
          return snake_dict


      def snake_dict_to_camel_dict(snake_dict, capitalize_first=False):
          def camelize(complex_type, capitalize_first=False):
              if complex_type is None:
                  return
              new_type = type(complex_type)()
              if isinstance(complex_type, dict):
                  for key in complex_type:
                      new_type[_snake_to_camel(key, capitalize_first)] = camelize(complex_type[key], capitalize_first)
              elif isinstance(complex_type, list):
                  for i in range(len(complex_type)):
                      new_type.append(camelize(complex_type[i], capitalize_first))
              else:
                  return complex_type
              return new_type

          return camelize(snake_dict, capitalize_first)


      def _snake_to_camel(snake, capitalize_first=False):
          if capitalize_first:
              return ''.join(x.capitalize() or '_' for x in snake.split('_'))
          else:
              return snake.split('_')[0] + ''.join(x.capitalize() or '_' for x in snake.split('_')[1:])


      def _camel_to_snake(name, reversible=False):
          def prepend_underscore_and_lower(m):
              return '_' + m.group(0).lower()

          if reversible:
              upper_pattern = r'[A-Z]'
          else:
              # Cope with pluralized abbreviations such as TargetGroupARNs
              # that would otherwise be rendered target_group_ar_ns
              upper_pattern = r'[A-Z]{3,}s$'

          s1 = re.sub(upper_pattern, prepend_underscore_and_lower, name)
          # Handle when there was nothing before the plural_pattern
          if s1.startswith("_") and not name.startswith("_"):
              s1 = s1[1:]
          if reversible:
              return s1

          first_cap_pattern = r'(.)([A-Z][a-z]+)'
          all_cap_pattern = r'([a-z0-9])([A-Z]+)'
          s2 = re.sub(first_cap_pattern, r'\\1_\\2', s1)
          return re.sub(all_cap_pattern, r'\\1_\\2', s2).lower()


      def dict_merge(a, b):
          if not isinstance(b, dict):
              return b
          result = deepcopy(a)
          for k, v in b.items():
              if k in result and isinstance(result[k], dict):
                  result[k] = dict_merge(result[k], v)
              else:
                  result[k] = deepcopy(v)
          return result


      def recursive_diff(dict1, dict2):
          if not all((isinstance(item, MutableMapping) for item in (dict1, dict2))):
              raise TypeError("Unable to diff 'dict1' %s and 'dict2' %s. "
                              "Both must be a dictionary." % (type(dict1), type(dict2)))

          left = dict((k, v) for (k, v) in dict1.items() if k not in dict2)
          right = dict((k, v) for (k, v) in dict2.items() if k not in dict1)
          for k in (set(dict1.keys()) & set(dict2.keys())):
              if isinstance(dict1[k], dict) and isinstance(dict2[k], dict):
                  result = recursive_diff(dict1[k], dict2[k])
                  if result:
                      left[k] = result[0]
                      right[k] = result[1]
              elif dict1[k] != dict2[k]:
                  left[k] = dict1[k]
                  right[k] = dict2[k]
          if left or right:
              return left, right
          return None
      PYTHON

    # ansible.module_utils.parsing.convert_bool - the BOOLEANS_TRUE/
    # BOOLEANS_FALSE tables and boolean() converter, which custom
    # modules import directly when they parse a loose boolean
    # themselves. Adopted from ansible-core's own file minus the
    # _no_six deprecation hook (a py2-compat remnant no py3 module path
    # exercises).
    CONVERT_BOOL_PY_SHIM = <<-PYTHON
      import collections.abc

      from ansible.module_utils.common.text.converters import to_text


      BOOLEANS_TRUE = frozenset(('y', 'yes', 'on', '1', 'true', 't', 1, 1.0, True))
      BOOLEANS_FALSE = frozenset(('n', 'no', 'off', '0', 'false', 'f', 0, 0.0, False))
      BOOLEANS = BOOLEANS_TRUE.union(BOOLEANS_FALSE)


      def boolean(value, strict=True):
          if isinstance(value, bool):
              return value

          normalized_value = value

          if isinstance(value, (str, bytes)):
              normalized_value = to_text(value, errors='surrogate_or_strict').lower().strip()

          if not isinstance(value, collections.abc.Hashable):
              normalized_value = None

          if normalized_value in BOOLEANS_TRUE:
              return True
          elif normalized_value in BOOLEANS_FALSE or not strict:
              return False

          raise TypeError("The value '%s' is not a valid boolean. Valid booleans include: %s" % (to_text(value), ', '.join(repr(i) for i in BOOLEANS)))
      PYTHON

    # ansible-core's ansible/module_utils/ansible_release.py is the
    # running release's own metadata, and modules read `__version__` out
    # of it (issue #843). The version is the ansible-core release this
    # engine reproduces (ANSIBLE_TARGET_VERSION, the same value the
    # `ansible_version` magic variable reports) rather than a second
    # literal, so it tracks a compatibility-target bump.
    ANSIBLE_RELEASE_PY_SHIM = <<-python
      __version__ = '#{ANSIBLE_TARGET_VERSION}'
      __author__ = 'Ansible, Inc.'
      __codename__ = 'What Is and What Should Never Be'
      python

    # ansible.module_utils.common.warnings - the global warning and
    # deprecation accumulators real basic.py merges into the module
    # result (issue #908). The shim carries the same
    # warn/deprecate/get_warning_messages/get_deprecation_messages/
    # get_warnings/get_deprecations/error_as_warning surface.
    #
    # A deprecation is recorded in the two shapes real produces for one:
    # `deprecation_as_dict`'s wire dict (msg/collection_name/version/
    # deprecator, what a registered result carries) and the console line
    # Display formats from it (msg + the removal sentence naming the
    # collection and version + the help text). The console text is the
    # dedup key, exactly as Display dedups on the formatted message. A
    # caller that resolves its own deprecator (the `_text` and
    # `_collections_compat` shims, which are ansible-core's own module_utils)
    # passes it as a plain {'resolved_name': ..., 'type': None} dict;
    # deprecate() records it as given, like real's get_best_deprecator does
    # for a caller inside module_utils.
    WARNINGS_PY_SHIM = <<-PYTHON
      _global_warnings = {}
      _global_deprecations = {}


      def _record_warning(message):
          _global_warnings[str(message)] = None


      def warn(warning, *, help_text=None, obj=None):
          _record_warning(warning)


      def error_as_warning(msg, exception, *, help_text=None, obj=None):
          _record_warning(msg or str(exception))


      def _join_sentences(first, second):
          first = (first or '').strip()
          second = (second or '').strip()
          if first and first[-1] not in ('!', '?', '.'):
              first += '.'
          if second and second[-1] not in ('!', '?', '.'):
              second += '.'
          if first and not second:
              return first
          if not first and second:
              return second
          return ' '.join((first, second))


      def _plugin_type_name(plugin_type):
          if plugin_type is None:
              return None
          return str(plugin_type)


      def _deprecation_console_text(msg, version, date, resolved_name, plugin_type, help_text):
          # Mirrors Display's get_deprecation_message_with_plugin_info
          # (ansible-core 2.21): the removal sentence names the plugin
          # and collection the deprecator resolved to, and an
          # indeterminate deprecator (no type) contributes neither.
          if not plugin_type:
              collection = resolved_name
              plugin_fragment = ''
          elif resolved_name == 'ansible.builtin':
              plugin_type_name = _plugin_type_name(plugin_type) if _plugin_type_name(plugin_type) == 'module' else '%s plugin' % _plugin_type_name(plugin_type)
              collection = resolved_name
              plugin_fragment = 'the %s API' % plugin_type_name
          else:
              parts = (resolved_name or '').split('.')
              plugin_name = parts[-1] if parts else ''
              plugin_type_name = _plugin_type_name(plugin_type) if _plugin_type_name(plugin_type) == 'module' else '%s plugin' % _plugin_type_name(plugin_type)
              collection = '.'.join(parts[:2]) if len(parts) > 2 else None
              plugin_fragment = '%s %r' % (plugin_type_name, plugin_name)

          if collection and plugin_fragment:
              plugin_fragment += ' in'

          if collection == 'ansible.builtin':
              collection_fragment = 'ansible-core'
          elif collection:
              collection_fragment = 'collection %r' % collection
          else:
              collection_fragment = ''

          if not collection:
              when_fragment = 'in the future'
          elif date:
              when_fragment = 'in a release after %s' % date
          elif version:
              when_fragment = 'version %s' % version
          else:
              when_fragment = 'in a future release'

          from_fragment = 'from' if (plugin_fragment or collection_fragment) else ''
          deprecation_msg = ' '.join(f for f in ['This feature will be removed', from_fragment, plugin_fragment, collection_fragment, when_fragment] if f) + '.'
          text = _join_sentences(msg, deprecation_msg)
          if help_text:
              text = _join_sentences(text, help_text)
          return text


      def deprecate(msg, version=None, date=None, collection_name=None, *, deprecator=None, help_text=None, obj=None):
          resolved_name = None
          plugin_type = None
          if isinstance(deprecator, dict):
              resolved_name = deprecator.get('resolved_name')
              plugin_type = deprecator.get('type')
          elif collection_name:
              resolved_name = collection_name
          # Real deprecation_as_dict: the wire collection_name is the
          # deprecator's first two dotted parts, or null only when the
          # deprecator is indeterminate (no resolved_name).
          wire_collection = '.'.join(resolved_name.split('.')[:2]) if resolved_name else None
          text = _deprecation_console_text(msg, version, date, resolved_name, plugin_type, help_text)
          record = {'msg': msg, 'collection_name': wire_collection}
          if date:
              record['date'] = date
          else:
              record['version'] = version
          # The module result serializes each DeprecationSummary with its
          # resolved PluginInfo last (deprecation_summary's transform),
          # while the public get_deprecation_messages() view omits it.
          record['deprecator'] = {'resolved_name': resolved_name, 'type': plugin_type}
          _global_deprecations[text] = record


      def _public_deprecation_record(record):
          public = {'msg': record['msg'], 'collection_name': record['collection_name']}
          if 'date' in record:
              public['date'] = record['date']
          else:
              public['version'] = record.get('version')
          return public


      def get_warning_messages():
          return tuple(_global_warnings)


      def get_deprecation_messages():
          return tuple(_public_deprecation_record(record) for record in _global_deprecations.values())


      def get_deprecation_result_entries():
          return [dict(record) for record in _global_deprecations.values()]


      def get_deprecation_console_texts():
          return list(_global_deprecations)


      def get_warnings():
          return list(_global_warnings)


      def get_deprecations():
          return [_public_deprecation_record(record) for record in _global_deprecations.values()]
      PYTHON

    # Parses the module's stdout into its result JSON: Ansible modules
    # print a JSON object (pretty or single-line), possibly preceded by
    # other output (warnings, prints) that Ansible also strips.
    # Walks backwards from the end for the first offset where a JSON
    # object parse succeeds.
    def parse_module_output(stdout : String, plugin_markers : Bool = false) : JSON::Any?
      idx = stdout.size
      # Guard idx > 0: rindex(char, -1) counts from the END of the string,
      # so a failed parse of a JSON object starting at offset 0 re-found
      # the same '{' forever (issue #3630: a module result with a lone
      # surrogate escape hung py_module instead of failing).
      while idx > 0 && (pos = stdout.rindex('{', idx - 1))
        # BigJson, not JSON.parse: a module can print an integer wider
        # than Int64 (Python ints are unbounded), which plain JSON.parse
        # turns into an "Invalid Int64" raise - the whole result silently
        # became nil. The bigint-aware parse marks those literals instead
        # (see Krikri::BigJson), and everything downstream already
        # understands the marker.
        parsed = begin
          Krikri::BigJson.parse(stdout[pos..], escape_user_strings: false, plugin_markers: plugin_markers)
        rescue JSON::ParseException
          nil
        end
        if parsed
          return parsed if parsed.as_h?
        end
        break if pos == 0
        idx = pos
      end
      nil
    end

    # Real basic.py's fail_json(exception=...) wraps the exception in an
    # ErrorSummary event chain whose dumped shape krikri keeps dropping
    # (issue #557: a plain-string traceback is hidden the same way), yet
    # real ansible composes the "[ERROR] <msg>: <cause>" header from the
    # chain's cause messages (issue #384: run_command's missing-binary
    # Popen OSError). Extracts those cause messages, deepest chain included;
    # nil when the result carries no ErrorSummary object.
    def error_exception_summary(result : JSON::Any) : String?
      summary = result["exception"]?.try(&.as_h?)
      return nil unless summary && summary["__ansible_type"]?.try(&.as_s?) == "ErrorSummary"
      msgs = [] of String
      node = summary.dig?("event", "chain")
      while node
        break unless chain = node.as_h?
        if msg = chain.dig?("event", "msg").try(&.as_s?)
          msgs << msg unless msg.empty?
        end
        node = chain.dig?("event", "chain")
      end
      return nil if msgs.empty?
      msgs.join(": ")
    end

    # Recovers the message of a module's uncaught exception from the raw
    # run's stderr. Real Ansible wraps every module run in an Exception
    # handler (AnsiballZ's loader) and reports the exception as a clean
    # module failure - but only Exception: SystemExit,
    # KeyboardInterrupt and GeneratorExit pass through unhandled there,
    # so they return nil here too. "" means the exception had no
    # message (bare `raise SomeError()`, which Ansible spells
    # "Module failed."), nil means no parseable traceback at all. An
    # explicit cause chain (`raise X from Y`) joins each direct cause's
    # message with ": ", outer first, deepest last - the way Ansible's
    # msg renders the chain (issue #523); implicit context ("During
    # handling of the above exception, another exception occurred")
    # contributes nothing, keeping only the final traceback's message.
    def uncaught_exception_detail(stderr : String) : String?
      marker = "Traceback (most recent call last):"
      final_idx = stderr.rindex(marker)
      return nil unless final_idx
      pair = traceback_message(stderr[(final_idx + marker.size)..])
      return nil unless pair
      detail, exc_class = pair
      return nil if exc_class.in?("SystemExit", "KeyboardInterrupt", "GeneratorExit")
      messages = [detail]
      # Walk backwards across the direct-cause separators, keeping only
      # explicit cause links: `raise X from Y` prints Y's section first, then
      # the separator, then X's traceback. The separator must sit directly
      # before the section it causes (blank lines only in between), and an
      # unparseable cause ends the chain.
      cursor = final_idx
      loop do
        break unless cursor > 0
        sep_idx = stderr.rindex(DIRECT_CAUSE_SEPARATOR, cursor - 1)
        break unless sep_idx
        gap = stderr[(sep_idx + DIRECT_CAUSE_SEPARATOR.size)...cursor]
        break unless gap.blank?
        pair = cause_message(stderr[0...sep_idx])
        break unless pair
        messages << pair[0]
        start = pair[1]
        break unless start
        cursor = start
      end
      messages.join(": ")
    end

    DIRECT_CAUSE_SEPARATOR = "The above exception was the direct cause of the following exception:"

    # The cause section's message and the index of its own traceback header
    # (nil for a cause constructed inline - `raise X from ValueError("msg")`
    # was never raised, so Python prints no "Traceback" header for it and
    # nothing can chain further back). nil when no parseable cause message
    # precedes the separator.
    private def cause_message(text : String) : {String, Int32?}?
      marker = "Traceback (most recent call last):"
      if idx = text.rindex(marker)
        pair = traceback_message(text[(idx + marker.size)..]) || return nil
        return {pair[0], idx}
      end
      lines = text.lines
      i = lines.size - 1
      while i >= 0 && lines[i].empty?
        i -= 1
      end
      msg_lines = [] of String
      while i >= 0
        line = lines[i]
        break if line.empty? || line.starts_with?(' ') || line.starts_with?('\t') ||
                 line.starts_with?(marker) ||
                 line.starts_with?("During handling of the above exception")
        msg_lines << line
        i -= 1
      end
      return nil if msg_lines.empty?
      msg_lines.reverse!
      first = msg_lines.first
      match = first.match(/\A[A-Za-z_][\w.]*/) || return nil
      rest = first[match[0].size..]
      return nil unless rest.empty? || rest.starts_with?(": ")
      detail = rest.empty? ? "" : rest[2..]
      unless msg_lines.size == 1
        detail = "#{detail}\n#{msg_lines[1..].join("\n")}"
      end
      {detail, nil}
    end

    # One traceback section's exception message (leading exception line plus
    # any non-indented continuation lines) and its exception class name.
    # Stops at the next traceback header or chained-exception separator, so
    # an earlier section's parse never swallows the section boundary; nil
    # when the section doesn't open with a parseable exception line.
    private def traceback_message(section : String) : {String, String}?
      msg_lines = [] of String
      section.each_line do |line|
        next if line.empty? || line.starts_with?(' ') || line.starts_with?('\t')
        break if line.starts_with?("Traceback (most recent call last):") ||
                 line.starts_with?("During handling of the above exception") ||
                 line.starts_with?(DIRECT_CAUSE_SEPARATOR)
        msg_lines << line
      end
      first = msg_lines.first?
      return nil unless first
      # An exception line starts with the class name (possibly dotted);
      # anything else means this isn't a parseable Python traceback.
      match = first.match(/\A[A-Za-z_][\w.]*/)
      return nil unless match
      rest = first[match[0].size..]
      return nil unless rest.empty? || rest.starts_with?(": ")
      detail = rest.empty? ? "" : rest[2..]
      if extra = msg_lines[1..]?
        detail = "#{detail}\n#{extra.join("\n")}" unless extra.empty?
      end
      {detail, match[0]}
    end
  end
end
