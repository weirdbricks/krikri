require "../playbook_parser"

module Krikri
  class PlaybookParser
    # Raises UnresolvedModuleError only for tombstoned names (Ansible's exact
    # wording; source spelling echoed). The RESOLVED FQCN is consulted too, and
    # unresolved names get the builtin-runtime redirect hop (issue #8).
    # source_*/prefix build the RemovedModuleError render where available.
    def self.raise_unresolvable_module_error(as_written : String, resolved : String? = nil, source_file : String? = nil, source_map : YamlSourceMap? = nil, prefix : String = "") : Nil
      # A templated module name resolves (or fails) at run time, never
      # here - the raw `{{ }}` text is not an unresolvable name.
      return if as_written.includes?("{{")
      # An external module plugin (issue #1755) shadows a BARE tombstoned
      # name exactly like a role's own `library/<name>` source does:
      # supplying your own implementation of a module Ansible removed is a
      # normal reason to build one. Deliberately bare names only - the same
      # narrowing the library/ escape above documents, since real refuses an
      # FQCN tombstone (`community.general.docker_service`, ...) at load no
      # matter what the controller has locally.
      return if !as_written.includes?('.') && RuntimePluginRegistry.registered?(as_written)

      name = as_written
      tombstoned = REMOVED_MODULE_TOMBSTONES.has_key?(as_written)
      if !tombstoned && resolved && resolved != as_written &&
         REMOVED_MODULE_TOMBSTONES.has_key?(resolved)
        name = resolved
        tombstoned = true
      end

      if custom = tombstoned ? REMOVED_MODULE_TOMBSTONES[name]? : nil
        raise RemovedModuleError.new(custom,
          origin_error_render(custom, source_file, source_map, prefix))
      end

      if resolved.nil? && (target = redirected_tombstone_name(as_written))
        if custom = REMOVED_MODULE_TOMBSTONES[target]?
          raise RemovedModuleError.new(custom,
            origin_error_render(custom, source_file, source_map, prefix))
        end
      end

      return unless tombstoned
      raise_unresolved_module_refusal(as_written, source_file, source_map, prefix)
    end

    # Whether real's load-time loader would refuse this module/action name
    # as a tombstoned removal - the as-written or resolved spelling, or (for
    # a name krikri does not resolve natively) the builtin-runtime redirect
    # target. Same verdict as raise_unresolvable_module_error (modulo its
    # early returns for templated names and registered bare plugins);
    # that one needs the removal NAME to pick its message, this one only the
    # verdict, for callers that must not raise (a legacy action:/
    # local_action: directive is never resolved at load, see
    # definitively_unresolvable_name?).
    private def self.tombstoned_module?(as_written : String, resolved : String?) : Bool
      return true if REMOVED_MODULE_TOMBSTONES.has_key?(as_written)
      return true if resolved && resolved != as_written && REMOVED_MODULE_TOMBSTONES.has_key?(resolved)
      resolved.nil? && !redirected_tombstone_name(as_written).nil?
    end

    # The builtin-runtime redirect hop for a BARE name krikri does not
    # resolve natively: the redirect table's keys are bare leaf names (the
    # builtin runtime's only dotted modules keys are the .ps1 Windows
    # variants), so the builtin/legacy qualifications real also folds away
    # are stripped first. Returns the tombstoned target FQCN, else nil.
    private def self.redirected_tombstone_name(as_written : String) : String?
      leaf = as_written
      leaf = leaf["ansible.builtin.".size..] if leaf.starts_with?("ansible.builtin.")
      leaf = leaf["ansible.legacy.".size..] if leaf.starts_with?("ansible.legacy.")
      return nil if leaf.empty? || leaf.includes?('.')
      target = CollectionIndex.builtin_module_redirect(leaf) || return nil
      target_parts = target.split('.')
      return nil unless target_parts.size >= 3 &&
                        CollectionIndex.known_collection?(target_parts[0], target_parts[1])
      REMOVED_MODULE_TOMBSTONES.has_key?(target) ? target : nil
    end

    # Whether real's loader would fail to find this module/action name
    # outright, as opposed to merely finding nothing here because krikri has
    # not ported it: a tombstoned removal, a reference_resolves? verdict of
    # resolves: false, an FQCN whose namespace.collection the capture never
    # saw at all, or a name the PINNED collection release ships neither half
    # of. A nil verdict stays undecidable - the controller may well have the
    # module installed - and only a legacy action:/local_action: directive
    # asks, because that is the one task shape real resolves per host at run
    # time (see Task#unresolvable_directive_module).
    private def self.definitively_unresolvable_name?(module_name : String,
                                                     resolved : String?,
                                                     resolution : CollectionIndex::Resolution,
                                                     adjacent_root : String?) : Bool
      return true if tombstoned_module?(module_name, resolved)
      return false if resolved
      return true if resolution[:resolves] == false
      parts = module_name.split('.')
      if resolution[:resolves].nil? && parts.size >= 3
        ns, coll = parts[0], parts[1]
        return true if ns != "ansible" &&
                       !CollectionIndex.known_collection?(ns, coll) &&
                       !CollectionIndex.playbook_collection?(ns, coll, adjacent_root)
      end
      if parts.size >= 3 && CollectionIndex.pinned_release_ships_nothing?(module_name)
        return true unless CollectionIndex.playbook_collection?(parts[0], parts[1], adjacent_root)
      end
      false
    end

    # THE emitter for definite-miss load refusals ("couldn't resolve module/action",
    # rc=4 + Origin; live-verified vs 2.19.11): one wording/render/raise shape
    # for every miss kind so call sites cannot drift. Source-less callers stay bare.
    private def self.raise_unresolved_module_refusal(as_written : String, source_file : String?, source_map : YamlSourceMap?, prefix : String) : NoReturn
      message = "couldn't resolve module/action '#{as_written}'. " \
                "This often indicates a misspelling, missing collection, or incorrect module path."
      render = nil
      if source_file && source_map && source_map.at?(prefix)
        render = origin_error_render(message, source_file, source_map, prefix)
      end
      raise UnresolvedModuleError.new(message, render)
    end

    # A bare/ansible.legacy. name served by library/<name> resolves BEFORE any
    # collection lookup: no tombstone, no redirect deprecation (issues #724/#2329;
    # live-verified vs 2.21.6). Core ACTION-plugin names are exempt (loader order).
    def self.bare_name_with_library_source?(module_name : String, role_path : String?, playbook_dir : String?) : Bool
      name = legacy_namespace_leaf(module_name) || module_name
      return false if name.includes?('.') || CollectionIndex.builtin_action_plugin?(name)
      memo = parse_memo
      if memo
        key = "#{name}\0#{role_path}\0#{playbook_dir}"
        if (known = memo.library_source_answers[key]?)
          return known
        end
        answer = CollectionIndex.library_module?(name, role_path, playbook_dir)
        memo.library_source_answers[key] = answer
        return answer
      end
      CollectionIndex.library_module?(name, role_path, playbook_dir)
    end

    # One task's library-shadow answer (issue #3287): the filesystem
    # probes behind bare_name_with_library_source? run at most once per
    # (module, role_path, playbook_dir) per parse, memoised on ParseMemo,
    # and a parse_task computes it lazily at most once instead of paying
    # it at every refusal site below.
    class LibraryShadow
      getter module_name : String
      getter role_path : String?
      getter playbook_dir : String?
      @shadowed : Bool?

      def initialize(@module_name : String, @role_path : String?, @playbook_dir : String?)
      end

      def shadowed? : Bool
        shadowed = @shadowed
        return shadowed unless shadowed.nil?
        @shadowed = PlaybookParser.bare_name_with_library_source?(@module_name, @role_path, @playbook_dir)
      end
    end

    # Whether a name krikri's tables call unresolvable is answered by
    # something this engine does not model as a collection plugin: a role's
    # or playbook's own `library/` source (which shadows a collection), an
    # external module plugin (issue #1755), or the PLAYBOOK-ADJACENT
    # `collections/` tree a round hard-links beside its entry playbook. Real's
    # loader searches all of those, so none of them is the load-time miss its
    # couldn't-resolve refusal is for.
    private def self.unresolved_name_escape?(module_name : String, library_shadowed : Bool, role_path : String?,
                                             playbook_dir : String?, adjacent_root : String?) : Bool
      return true if library_shadowed
      return true if RuntimePluginRegistry.registered?(module_name)

      adjacent_collection_answers?(module_name, adjacent_root)
    end

    # Whether that adjacent tree answers the name: the collection itself for an
    # FQCN, or - for a bare name - a release shipping the module/action file or
    # the redirect target's own collection. The last half is the presence-only
    # test the redirect refusals above use, whose comment covers the accepted
    # release-version limit.
    private def self.adjacent_collection_answers?(module_name : String, adjacent_root : String?) : Bool
      parts = module_name.split('.')
      return CollectionIndex.playbook_collection?(parts[0], parts[1], adjacent_root) if parts.size >= 3
      return true if CollectionIndex.playbook_tree_provides_module?(module_name, adjacent_root)
      return false unless target = CollectionIndex.builtin_module_redirect(module_name)
      CollectionIndex.playbook_collection_provides?(target, adjacent_root)
    end

    # Ansible validates `register:`'s value as a variable-name
    # identifier at task-load time and refuses the whole run for anything
    # else - see InvalidRegisterError's own comment. The value is checked
    # RAW: Ansible never templates a register: value, so
    # `register: '{{ var }}'` is rejected whatever var resolves to
    # (webbylab.sources, round 900914).
    REGISTER_NAME_RULES = "Variable names must be strings starting with a letter or underscore character, " \
                          "and contain only letters, numbers and underscores."

    def self.validate_register_name(value : String, source_file : String? = nil, source_map : YamlSourceMap? = nil, prefix : String = "", native : YAML::Any? = nil) : Nil
      # A register: dict is Ansible's projection form (`register: {foo:
      # bar}` binds foo to bar's lookup); its KEYS are validated by
      # validate_variable_name too, at their own positions (live-verified
      # vs 2.21.6). A valid dict returns here and keeps the projections,
      # whose execution this engine models separately.
      # register: null is no register at all in real (`if value is
      # None: return` in Task._validate_register) - the task runs, it
      # does not refuse.
      return if native && native.raw.nil?
      if native && (mapping = native.as_h?)
        mapping.each_key do |key|
          validate_register_name(register_key_text(key), source_file, source_map, prefix, key)
        end
        return
      end
      # A non-string native is always invalid (validate_variable_name
      # requires isinstance str) even when its text happens to read as an
      # identifier - `register: true` stringifies to "true", which the
      # identifier test alone would wave through.
      early_type = register_name_type(native, value)[0]
      return if early_type.nil? && register_identifier?(value)

      # validate_variable_name reports f'name {name!r}' (backslash doubled, quote
      # switching; devnullcake.redhat-subscription, issue #1218) and names the type
      # for non-strings (issue #2673); bool/None lose their Origin tag (2.21.6).
      type_name, display = register_name_type(native, value)
      invalid = Krikri.invalid_variable_name_text(display, type_name, ->(text : String) { ResultDisplay.python_repr_string(text) })
      message = "Invalid 'register' specified: #{invalid} #{REGISTER_NAME_RULES}"
      # Ansible prints the Origin of the register VALUE (the opening
      # quote), not the task's own mapping, with a caused-by chain: the
      # task-level "Invalid 'register' specified." refusal causing the
      # bare variable-name error, whose help text carries the
      # variable-name rules. Same two-segment shape as
      # static_import_undefined_render.
      render = nil
      if source_file && source_map && (pos = source_map.at?("#{prefix}/register"))
        origin = ErrorBlock.origin_context(File.expand_path(source_file), pos[0], pos[1])
        help = REGISTER_NAME_RULES
        cause_node = case type_name
                     when "bool"
                       ErrorBlock::Node.new(invalid, source_context: unknown_origin_excerpt(display), help_text: help)
                     when "NoneType"
                       ErrorBlock::Node.new("#{invalid} #{help}")
                     else
                       ErrorBlock::Node.new(invalid, source_context: origin, help_text: help)
                     end
        node = if type_name == "bool"
                 ErrorBlock::Node.new("Invalid 'register' specified.", source_context: unknown_origin_excerpt(display))
               else
                 ErrorBlock::Node.new("Invalid 'register' specified.", source_context: origin)
               end
        node.with_chain(ErrorBlock::DIRECT_CAUSE, true, cause_node)
        render = "[ERROR]: " + ErrorBlock.format_event(node)
      end
      raise InvalidRegisterError.new(message, render)
    end

    # The wire text of one register-projection key: its Python str()
    # spelling for the scalar key types (bool -> "True"), the YAML text
    # otherwise (a date key cannot be a projection name anyway - it
    # refuses by type).
    private def self.register_key_text(key : YAML::Any) : String
      case raw = key.raw
      when Bool then python_bool_text(raw)
      when Nil  then "None"
      else           key.to_s
      end
    end

    # validate_variable_name's (type name, display text) for a register
    # literal: a string value has no type name and displays as itself;
    # a non-string scalar displays through Python str() (bool -> "True",
    # None -> "None") and names its native type; a container or a YAML
    # timestamp names 'list'/'dict'/'date'/'datetime' and displays
    # nothing (the refusal drops its name entirely).
    private def self.register_name_type(native : YAML::Any?, value : String) : {String?, String}
      return {nil, value} unless native
      case raw = native.raw
      when Int64, Int32 then {"int", raw.to_s}
      when Float64      then {"float", PyDump.py_float_repr(raw).downcase}
      when Bool         then {"bool", python_bool_text(raw)}
      when Nil          then {"NoneType", "None"}
      when Time
        # A bare date renders date-only through Python's str(); any
        # time part (even midnight) is a datetime - decide from the
        # Python text, never Crystal's Time#to_s (which appends a UTC
        # suffix to a bare date too).
        {Krikri.python_yaml_time_text(raw).size > 10 ? "datetime" : "date", value}
      when Array then {"list", value}
      when Hash  then {"dict", value}
      else            {nil, value}
      end
    end

    # Python's str.isidentifier semantics, which is what Ansible's
    # own check (validate_variable_names) ultimately rests on: first
    # character a letter or underscore, the rest letters, digits or
    # underscores.
    private def self.register_identifier?(value : String) : Bool
      return false if value.empty?

      value.chars.each_with_index do |char, index|
        return false unless char.letter? || char == '_' || (index > 0 && char.number?)
      end

      true
    end

    # Deliberately no "krikri hasn't implemented this" sibling: the
    # executor's lazy reachable_unavailable_modules machinery owns that
    # verdict (round 811000, KNOWN_MISSING.md).

    # Resolves a module key to its AVAILABLE_PLUGINS entry: FQCN/pseudo unchanged,
    # else collections: scope first (external module/file/action plugin; issues
    # #1757/#2816/#2821), then legacy paths / builtin-runtime redirect. nil if none.
    def self.resolve_module_name(raw : String, collections : Array(String)? = nil,
                                 collection_root : String? = nil) : String?
      if collections && !raw.includes?('.')
        # Real resolves the ACTION handler first, scope then core: a scoped action plugin
        # wins over core's (live-verified vs 2.21.6) and core action beats a scoped
        # module file (#2816). No action plugin anywhere falls through to modules.
        return nil if scoped_collection_action_plugin?(raw, collections, collection_root)
        unless CollectionIndex.builtin_action_plugin?(raw)
          claimed, target = scoped_collection_module_name(raw, collections, collection_root)
          return target if claimed
        end
      end
      return MODULE_ALIASES[raw] if MODULE_ALIASES.has_key?(raw)
      return raw if raw.includes?('.') && AVAILABLE_PLUGINS.includes?(raw)
      # An external module plugin (issue #1755) is registered, not compiled
      # in: resolving it here is the whole of "registration" - the task is
      # left with a real module name, so `Task#unavailable_module` is never
      # set and the task is dispatched rather than skipped.
      return raw if RuntimePluginRegistry.registered?(raw)

      if raw.includes?('.')
        # ansible.legacy.<leaf> is the pre-collections lookup (legacy paths + builtin
        # redirect), never a collection FQCN. Unresolved leaves take the unavailable
        # flow, whose py runner finds library/<leaf> (issue #2791).
        if leaf = legacy_namespace_leaf(raw)
          if target = legacy_builtin_target(leaf)
            return target
          end
        end

        # A spelling ansible-core's own ansible_builtin_runtime.yml redirects
        # onto a module that moved out of ansible-core: real's loader chases
        # that hop and RUNS the target module, so the task must not be dropped
        # as an unavailable plugin. One shared lookup over the baked redirect
        # table, instead of a hand-copied MODULE_ALIASES pair per moved module
        # (issue #2341, darkwizard242.serverspec's `ansible.builtin.gem:`).
        if target = builtin_runtime_redirect_target(raw)
          return target
        end

        if collections
          collections.each do |collection|
            qualified = "#{collection}.#{raw}"
            return qualified if RuntimePluginRegistry.registered?(qualified)
          end
        end

        # Real chases a module's FULL redirect chain - ansible-core's own
        # runtime routing and then the target collection's plugin_routing -
        # before loading anything, so a bare name like `ec2_group:`
        # (amazon.aws.ec2_group -> amazon.aws.ec2_security_group) runs the
        # target module this engine implements (issue #3226).
        if target = redirect_chain_plugin_target(raw)
          return target
        end

        # An FQCR with subdir segments runs the RESOURCE module of that
        # collection, not a module named after the whole dotted leaf: real
        # executes plugins/modules/<resource>.py for
        # `ns.coll.subdir.resource`, so it maps onto this engine's own
        # plugin for the same `ns.coll.<resource>` name. Only when krikri's
        # captured collection tree really resolves it (see
        # CollectionIndex.fqcr_subdir_resolves?) - a subdir or resource the
        # captured release lacks is not something real would run either, and
        # this engine must not invent a module for it.
        if canonical = collection_subdir_module_name(raw)
          return canonical if AVAILABLE_PLUGINS.includes?(canonical)
        end

        return nil
      end

      # A bare name only searches legacy paths and the last-ditch
      # ansible.builtin.<leaf> builtin-runtime redirect: real's default
      # `collections:` list is empty, so its loader never scans an unscoped
      # collection (loader.py's collection-candidate branch is skipped).
      return raw if BARE_EXTENSION_MODULES.includes?(raw)
      # A registered bare spelling that does have a builtin-runtime redirect
      # keeps its as-written name in module result wording, which is the name
      # real passes the module as _name; a non-redirected bare entry such as
      # yum_versionlock must refuse instead of resolving.
      if AVAILABLE_PLUGINS.includes?(raw) && builtin_redirected_bare_name?(raw)
        return raw
      end
      if target = legacy_builtin_target(raw)
        return target
      end
      nil
    end

    # ansible.builtin/ansible.legacy are the fallback resolution path, not
    # playbook-adjacent collection trees.
    private def self.builtin_or_legacy_collection?(collection : String) : Bool
      collection == "ansible.builtin" || collection == "ansible.legacy"
    end

    private def self.builtin_or_legacy_collection?(parts : Array(String)) : Bool
      parts.size >= 2 && parts[0] == "ansible" && (parts[1] == "builtin" || parts[1] == "legacy")
    end

    # Whether one of the task's scoped collections answers the bare module
    # name *raw*, and the module name to run for it.
    #
    # The claimed flag exists because a collection that ships a module FILE
    # this engine has no native plugin for must stop the search and leave the
    # name unresolved: the task then takes the unavailable-module path, whose
    # PythonModuleRunner lookup runs that file on the target (real runs it
    # too). Falling through to the builtin name instead is exactly the
    # divergence of issue #2816 - the collection's `ping` lost to core's.
    private def self.scoped_collection_module_name(raw : String, collections : Array(String),
                                                   collection_root : String?) : {Bool, String?}
      collections.each do |collection|
        parts = collection.split('.')
        next if parts.size < 2
        # ansible.builtin/ansible.legacy ARE the fallback path, and no
        # playbook-adjacent tree sits under those names.
        next if builtin_or_legacy_collection?(parts)
        qualified = "#{collection}.#{raw}"
        return {true, qualified} if RuntimePluginRegistry.registered?(qualified) ||
                                    AVAILABLE_PLUGINS.includes?(qualified)
        return {true, nil} if collection_ships_module?(collection, raw, collection_root)
      end
      {false, nil}
    end

    # Does one of the task's scoped collections ship
    # `plugins/action/<raw>.py`? Such a name is resolved by real's ACTION
    # loader, so the task must stay unresolved here and take the
    # unavailable-module path, whose action-plugin lookup runs that file on
    # the controller. It outranks both core's action plugins and every
    # module, and the first collection in scope that ships one answers the
    # name (issue #2821).
    private def self.scoped_collection_action_plugin?(raw : String, collections : Array(String),
                                                      collection_root : String?) : Bool
      collections.any? do |collection|
        parts = collection.split('.')
        next false if parts.size < 2
        next false if builtin_or_legacy_collection?(parts)
        collection_ships_plugin?(collection, raw, collection_root, "action")
      end
    end

    # Does the playbook-adjacent tree ship `plugins/modules/<leaf>.py` for
    # *collection*? That tree is the only collection input this engine reads
    # (see CollectionIndex's header and KNOWN_MISSING.md): installed
    # collections are never consulted, so a controller-installed release
    # cannot make a name resolve here.
    private def self.collection_ships_module?(collection : String, leaf : String,
                                              collection_root : String?) : Bool
      collection_ships_plugin?(collection, leaf, collection_root, "modules")
    end

    private def self.collection_ships_plugin?(collection : String, leaf : String,
                                              collection_root : String?, kind : String) : Bool
      memo = parse_memo
      if memo
        key = "#{collection}\0#{leaf}\0#{collection_root}\0#{kind}"
        if (known = memo.collection_plugin_answers[key]?)
          return known
        end
        dir = collection_tree_dir(collection, collection_root)
        answer = dir ? File.file?(File.join(dir, "plugins", kind, "#{leaf}.py")) : false
        memo.collection_plugin_answers[key] = answer
        return answer
      end
      dir = collection_tree_dir(collection, collection_root) || return false
      File.file?(File.join(dir, "plugins", kind, "#{leaf}.py"))
    end

    # `<dir>/collections/ansible_collections` - the adjacent-tree root
    # every collection lookup builds on (issue #3285 dedup).
    private def self.collections_tree_root(dir : String) : String
      File.join(dir, "collections", "ansible_collections")
    end

    # `<root>/collections/ansible_collections/<ns>/<coll>` for a two-part
    # collection name, nil when the root is unknown.
    private def self.collection_tree_dir(collection : String, collection_root : String?) : String?
      root = collection_root || return nil
      parts = collection.split('.')
      return nil if parts.size < 2
      File.join(collections_tree_root(root), parts[0], parts[1])
    end

    private def self.builtin_redirected_bare_name?(name : String) : Bool
      !CollectionIndex.builtin_module_redirect(name).nil? ||
        !CollectionIndex.builtin_action_redirect(name).nil?
    end

    # The builtin-runtime redirect target for ansible.builtin./ansible.legacy. names
    # (or nil). A bare name reaches the same hop through legacy_builtin_target
    # (bare yum: stays native); qualified spellings reach a plugin only through this hop.
    private def self.builtin_runtime_redirect_target(raw : String) : String?
      parts = raw.split('.')
      return nil unless parts.size >= 3 && parts[0] == "ansible"
      return nil unless builtin_or_legacy_collection?(parts)
      redirect_chain_plugin_target(raw)
    end

    # The plugin this engine runs for a name whose redirect chain ends on
    # an implemented module, nil when the chain is a no-op or ends on
    # something unported. Shared by the builtin-namespace, legacy and
    # general bare/collection spelling paths so real's full chain (both
    # routing tables) is followed in one place.
    private def self.redirect_chain_plugin_target(raw : String) : String?
      target = CollectionIndex.module_redirect_chain(raw)
      return nil if target == raw
      target = MODULE_ALIASES[target] if MODULE_ALIASES.has_key?(target)
      return target if AVAILABLE_PLUGINS.includes?(target) || RuntimePluginRegistry.registered?(target)
      nil
    end

    # The single leaf of an `ansible.legacy.<leaf>` spelling, nil for every
    # other shape. Real's loader only strips this exact three-part prefix
    # and then looks for a plugin named `<leaf>`; anything longer is just
    # an unresolvable dotted name there too.
    private def self.legacy_namespace_leaf(raw : String) : String?
      parts = raw.split('.')
      return nil unless parts.size == 3 && parts[0] == "ansible" && parts[1] == "legacy"
      parts[2]
    end

    # The ansible-core plugin a legacy-namespace leaf names: its builtin
    # module/action spelling first (real's legacy path ends at the builtin
    # package), then the ansible_builtin_runtime.yml redirect chain real
    # tries last-ditch as `ansible.builtin.<leaf>` (`ansible.legacy.gem:`
    # reaches community.general.gem that way, live-verified vs 2.21.6).
    # Third-party collection search paths are deliberately absent: real's
    # legacy lookup never scans them (`ansible.legacy.docker_compose_v2:`
    # is a couldn't-resolve refusal there).
    private def self.legacy_builtin_target(leaf : String) : String?
      qualified = "ansible.builtin.#{leaf}"
      return qualified if AVAILABLE_PLUGINS.includes?(qualified)
      if target = builtin_runtime_redirect_target(qualified)
        return target
      end
      nil
    end

    # Whether *name* is one of the spellings of ansible's raw: action. Raw's
    # args handling differs from the module it is aliased onto here (it is a
    # bare action plugin that reads only `_raw_params`/`executable`) - see
    # the parse_task filter that uses this.
    private def self.raw_action_name?(name : String) : Bool
      name == "raw" || name == "ansible.builtin.raw" || name == "ansible.legacy.raw"
    end

    # The canonical `ns.coll.resource` real's loader actually runs for an
    # FQCR whose extra segments are plugintype SUBDIRS
    # (`community.general.locale_gen.locale_gen`, issue #1253), or nil
    # when the name is not one or krikri's captured collection tree does
    # not resolve it.
    private def self.collection_subdir_module_name(raw : String) : String?
      parts = raw.split('.')
      return nil if parts.size < 4
      return nil unless CollectionIndex.fqcr_subdir_resolves?(raw)
      "#{parts[0]}.#{parts[1]}.#{parts[-1]}"
    end

    # Per-parse memo of file answers (issue #3287). Every parse, nested
    # parse and runtime include parse runs inside
    # collecting_reserved_warnings on one fiber, so a memo lives exactly
    # as long as one outermost parse on that fiber and is dropped when it
    # ends. Nothing is kept across parses: a task can rewrite a file
    # between two runtime includes, and two same-second same-length
    # writes share an mtime+size, so the mtime-validated source_lines
    # cache (warnings.cr) stays the cross-parse cache. The tables are keyed by
    # their full argument tuples rendered as one string; no IO runs while
    # a table is only being read.
    class ParseMemo
      property depth = 0
      getter collection_plugin_answers = {} of String => Bool
      getter library_source_answers = {} of String => Bool
      getter json_texts = {} of String => Bool
      getter loaded_vars_files = {} of String => Hash(String, JSON::Any)
      getter reserved_key_regexes = {} of String => Regex
      getter reserved_toplevel_regexes = {} of String => Regex
      getter parsed_playbooks = {} of String => {String, YAML::Any}
      getter parse_time_vars_cache = {} of String => {Hash(String, JSON::Any), String}
    end

    @@parse_memos = {} of Fiber => ParseMemo

    private def self.parse_memo : ParseMemo?
      @@parse_memos[Fiber.current]?
    end

    # The memoized template rendering of one vars_files candidate against
    # *vars* (issue #3287): parse_time_vars re-renders every entry on
    # every static-import resolution of a play. Keyed by the candidate
    # text; the vars snapshot it was rendered against is checked for
    # equality before reuse. Falls back to the raw candidate on any
    # error, exactly like the caller in load_play_vars_files_into.
    private def self.memoized_vars_files_render(candidate : String, vars : Hash(String, JSON::Any)) : String
      return candidate unless candidate.includes?("{{")
      memo = parse_memo
      if memo && (cached = memo.parse_time_vars_cache[candidate]?)
        snapshot, rendered = cached
        if snapshot.size == vars.size && snapshot.all? { |key, value| vars[key]? == value }
          return rendered
        end
      end
      rendered = begin
        VarSubstitutor.new(vars: vars).substitute(candidate)
      rescue
        candidate
      end
      if memo
        snapshot = Hash(String, JSON::Any).new
        vars.each { |key, value| snapshot[key] = value }
        memo.parse_time_vars_cache[candidate] = {snapshot, rendered}
      end
      rendered
    end
  end
end
