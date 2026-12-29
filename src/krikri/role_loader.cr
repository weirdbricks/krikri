require "yaml"
require "./unsafe_values"
require "json"
require "system/user"
require "./playbook_parser"
require "./vault"
require "./ansible_config"
require "./role_not_found_message"
require "./yaml_user_data"

module Krikri
  # RoleLoader - resolves and loads roles: entries for a play.
  #
  # A role is a directory (roles/<name>/) with a conventional layout:
  #   tasks/main.yml, handlers/main.yml, defaults/main.yml, vars/main.yml,
  #   meta/main.yml, files/, templates/
  #
  # Search order mirrors Ansible's _load_role_path: collection role dirs,
  # then <playbook_dir>/roles/<name>, the configured roles_path
  # (ANSIBLE_ROLES_PATH / ansible.cfg, else the Galaxy defaults - issue
  # #1478), <playbook_dir>/<name> itself, and finally the name as a
  # path relative to the working directory (see #resolve_role_dir).
  module RoleLoader
    # Process-wide parsed-YAML memo for role files: include_role: re-reads
    # the same tasks/handlers/defaults/vars/meta files on every invocation
    # (once per loop item, serial batch or repeated include) and YAML
    # parsing dominates that cost. Only the parsed YAML::Any tree is cached;
    # Task objects are still built fresh per invocation (the executor mutates
    # them - tags merge, role-context stamping, item binding). Role files are
    # static for the lifetime of a run, so there is no invalidation; the cache
    # is safe under cooperative scheduling (plain hash insert, no yield point).
    @@parsed_yaml_cache = Hash(String, YAML::Any).new

    private def self.role_file_text(path : String) : String
      Vault.maybe_decrypt(File.read(path))
    rescue ex : IO::Error
      # Ansible's DataLoader refuses an unreadable role file at load time
      # with its own "An error occurred while trying to read the file"
      # block (rc=4, no Origin); the per-play soft-skip must not eat it.
      raise UnreadableFileError.new(path, ex)
    rescue Vault::NoSecretsError
      raise VaultFileError.new(path, "Attempting to decrypt but no vault secrets found.")
    rescue Vault::Error
      raise VaultFileError.new(path, "Decryption failed (no vault secrets were found that could decrypt).")
    end

    private def self.cached_yaml(path : String) : YAML::Any
      @@parsed_yaml_cache.fetch(path) do
        text = role_file_text(path)
        UnsafeValues.mark_yaml_text(text, path)
        # Ansible's DataLoader refuses every file it reads (tasks, vars,
        # meta, ...) whose unquoted template parses as a collection key,
        # not just the playbook itself - role_loader is this codebase's
        # single doorway for role-file YAML, so the check lives here.
        PlaybookParser.check_template_quoting(path, text)
        # A YAML syntax error inside a role file (e.g. an unknown escape
        # in a double-quoted scalar in tasks/main.yml) is Ansible's
        # playbook-load refusal (rc=4, "[ERROR]: YAML parsing failed" with
        # the file's Origin block), not a per-play soft-skip - so it must
        # surface as YamlSyntaxError, the same class parse_string wraps
        # its own YAML.parse in, which the per-play rescue re-raises to
        # keep the Origin block intact. Letting the raw YAML::ParseException
        # escape instead got caught as a generic per-play failure and
        # degraded to "Warning: Failed to parse play N" + "No valid plays
        # found" (rc=1) - ansible prints neither.
        begin
          @@parsed_yaml_cache[path] = Krikri::YamlUserData.parse(text)
        rescue ex : YAML::ParseException
          raise YamlSyntaxError.new(path, text, ex)
        end
      end
    end

    # Role-file tasks carry their own source file + position map, the
    # way Ansible's task objects do - a task parsed from a role's
    # tasks/main.yml reports Origins against THAT file (live-verified vs
    # 2.19.11: an include_role: inside a role whose role name resolves
    # nowhere points its runtime error's Origin at
    # <role>/tasks/main.yml:<line>:<col> of the name value).
    private def self.cached_source_map(path : String) : YamlSourceMap
      @@source_map_cache.fetch(path) do
        map = YamlSourceMap.scan(role_file_text(path))
        # Inside the fetch block: the cache makes each file warn (and
        # scan) at most once per run, the way Ansible's DataLoader file
        # cache keeps its own duplicate-key warnings single-shot.
        PlaybookParser.warn_duplicate_map_keys(path, map)
        @@source_map_cache[path] = map
      end
    end

    @@source_map_cache = Hash(String, YamlSourceMap).new

    # Counter that mints each meta/main.yml dependency load's occurrence
    # id (issue #320): real ansible's role dedup is a RUN-time decision -
    # a reached-again identical dependency is silently skipped per host
    # only when an earlier occurrence actually completed a non-skipped
    # task for that host - so duplicate dependency occurrences are loaded
    # (their tasks tagged) instead of dropped at load time, and the
    # executor needs a token that distinguishes "the owner occurrence"
    # from "a later identical one". Run-counter semantics (monotone across
    # every load from every dependency chain, include_role: chains
    # included) are all that matters - hosts run tasks concurrently, so
    # the increment itself is Atomic, and the earliest effective
    # occurrence id just needs to be unique, not interesting.
    @@role_occurrence_seq = Atomic(Int64).new(0)

    private def self.next_role_occurrence_id : Int64
      @@role_occurrence_seq.add(1)
    end

    # Whether *name* resolves to a real role directory on the same search
    # path #resolve_role_dir uses. Public so PlaybookParser can refuse a
    # task-level `import_role:` naming an uninstalled role up front (rc=1,
    # zero tasks run), the way Ansible resolves it statically - round 180:
    # buluma.revealmd's `import_role: name: buluma.service`.
    #
    # *collections*/*default_collection* are the loading play's collection
    # scope (see Play#collections/#default_collection): a bare name one of
    # them ships resolves inside that collection, exactly as it does for
    # the real role load this check mirrors.
    def self.role_exists?(name : String, playbook_dir : String,
                          collections : Array(String) = [] of String,
                          default_collection : String? = nil) : Bool
      !scoped_role(name, playbook_dir, collections, default_collection)[1].nil?
    end

    # Real's Role._load_role_yaml refusal message for a *_from: name that
    # resolves to no file under the role (nil when it does resolve) -
    # public so PlaybookParser can reproduce real's parse-time refusal of
    # a STATIC import_role: whose tasks_from:/defaults_from:/vars_from:/
    # handlers_from: points nowhere (see RoleTasksFromFileError's own
    # comment). *playbook_dir* is one of the roots the role itself is
    # resolved from, so a caller with two candidate roots asks twice.
    def self.role_from_file_missing_message(name : String, playbook_dir : String, subdir : String, from : String,
                                            collections : Array(String) = [] of String,
                                            default_collection : String? = nil) : String?
      role_dir = scoped_role(name, playbook_dir, collections, default_collection)[1]
      return nil unless role_dir
      role_from_missing_reason(role_dir, subdir, from)
    end

    # A STATIC import_role:'s target role is compiled by real ansible at
    # PLAYBOOK LOAD time: the whole static import tree is expanded before
    # any play runs, ignoring `when:`, so a removed bare `include:`
    # anywhere in that tree refuses the whole run (rc=1) instead of
    # surfacing as a per-task "Failed to load role" at runtime - or never
    # surfacing at all when a false `when:` skips the branch (issue #598,
    # ovirt.infra). This pre-loads the role's entry tasks (and handlers,
    # which real loads with the role's data) purely to surface that
    # refusal: only the named load-time refusals propagate (see the rescue
    # list below), every other parse
    # failure keeps today's behaviour (the runtime load still owns it),
    # and the parsed tasks are discarded, so runtime behaviour is
    # unchanged. A role not found on disk pre-loads nothing - the runtime
    # load reports that failure exactly as before.
    def self.preload_static_import_role(name : String, play : Play, playbook_dir : String, tasks_from : String?, handlers_from : String? = nil, vars_from : String? = nil, defaults_from : String? = nil, public : Bool? = nil) : Nil
      name, role_dir = scoped_role(name, playbook_dir, play.collections, play.default_collection)
      return unless role_dir
      # import_role: is static for Ansible too (its callback_plugins
      # warning fires at playbook load, issue #596), but this engine
      # splices it through include_role's RUNTIME path - the parse-time
      # preload below is the only static hook, so the warning fires here.
      PythonFilterRunner.warn_unloadable_role_callback_plugins(role_dir, ansible_collection_name_for(name))
      # The static import's role load refuses the WHOLE playbook at load
      # time for a non-mapping vars//defaults/ entry point (rc=4, issue
      # #1129) - the same validation a play-level roles: entry gets in
      # load_role, raised here because real compiles the import's Role at
      # playbook load, before any play output.
      validate_role_vars_dir(name, role_dir, "vars", vars_from)
      validate_role_vars_dir(name, role_dir, "defaults", defaults_from)
      # Real compiles the static import's Role (including its vars_from:
      # vars file) into the play's per-role vars cache at playbook load,
      # BEFORE any task runs - so another load of the same role in the
      # same play, notably its meta/main.yml dependency run, evaluates
      # against those vars too (issue #742: sgaunet.devbox's meta
      # dependency on sgaunet.gh_role_installer ran before the parent's
      # own `import_role: {vars_from: devbox}` was ever reached, and real
      # still had `gh_role_installer_release_is_archive` defined for the
      # dependency's `when:` - live-verified vs 2.19: the dependency's
      # conditional error Origin pointed INTO the vars_from file). Only
      # the vars-file layer leaks - the import's own `vars:` did NOT
      # reach the dependency run (live-verified: undefined there).
      own_vars, own_var_origins = load_role_own_vars(role_dir, vars_from)
      # A private static import (public: false, converted) contributes
      # NOTHING to the play-wide layers - neither its vars file nor its
      # defaults/main.yml queue below (live-verified vs 2.21.6); the
      # defaults_from: file still only ever reaches the role's own
      # tasks through the runtime load.
      if public != false
        own_vars.each { |key, value| play.all_role_vars[key] = value }
        own_var_origins.each { |key, origin| play.all_role_var_origins[key] = origin }
        play.static_import_vars_published_dirs.add(role_dir)
        enqueue_static_import_scope(play, role_dir, playbook_dir)
      end
      chain = play.static_preload_chain
      # Ansible has NO cycle check while it statically expands a role's
      # import_role: - a role whose entry task file imports a role already
      # being expanded re-enters Role.load until Python's recursion limit
      # and aborts the whole run before any play output (live-verified vs
      # 2.21.6). Silently skipping the re-entry instead lets the import run
      # through the runtime include_role: path, which recurses until the
      # stack overflows (issue #2912).
      #
      # The in-flight key is the role's resolved entry task FILE, not its
      # directory: real re-enters Role.load for the same role even when a
      # nested import names a different tasks_from:, and only recurses if a
      # file it already loaded is reached again - `import_role: {name:
      # self, tasks_from: other.yml}` with a plain other.yml runs (verified
      # vs 2.21.6), while a tasks/main.yml that imports itself does not.
      tasks_path = resolve_role_tasks_path(role_dir, tasks_from)
      raise RoleDependencyCycleError.new(RECURSION_LOOP_MESSAGE) if chain.includes?(tasks_path)
      chain.add(tasks_path)
      begin
        load_tasks_file(tasks_path, play, name, nil, role_dir, playbook_dir)
        load_tasks_file(handlers_entry_path(role_dir, handlers_from), play, name, nil, role_dir, playbook_dir, handler: true)
      rescue e
        # Fallback by design: any other parse failure of the role's files
        # is reported by the runtime load, which owns that message.
        raise e if preload_refusal?(e)
      ensure
        chain.delete(tasks_path)
      end
    end

    # The errors the static-import preload re-raises instead of falling
    # back to the runtime load. The named refusals are Ansible's own
    # whole-run refusals for a static import: a non-mapping `vars:`
    # (rc=4, issue #815), an invalid `loop_control:` (issue #1768), a
    # tasks/handlers file that is not a list or holds a non-mapping entry,
    # a nested static import's re-entry (the parse_task call site attaches
    # its Origin). The file-level ones (bad YAML, a vault it cannot open,
    # unreadable) are refused while the import is compiled, before any PLAY
    # banner (live-verified vs 2.21.6); the runtime load printed the banner
    # first. Programming errors are never a fallback.
    private def self.preload_refusal?(e : Exception) : Bool
      case e
      when RemovedActionError, PlaybookParser::NonDictVarsError,
           PlaybookParser::LoopControlError, RoleTasksNotListError,
           RoleDependencyCycleError, MalformedImportedTasksError,
           YamlSyntaxError, VaultFileError, UnreadableFileError,
           TypeCastError, NilAssertionError, IndexError, KeyError
        true
      else
        false
      end
    end

    # Ansible compiles a STATIC import_role: into the play's own role
    # list, so the imported role - and every role its meta/main.yml
    # pulls in - lands in the same play-wide variable layers a `roles:`
    # entry does. That is what makes a default reachable from tasks
    # OUTSIDE the imported role at all, which is the whole point of the
    # "import it to stop the undeclared variable failure" idiom
    # (ome.omero_server's pre-tasks.yml imports ome.omero_common purely
    # so `omero_common_basedir` resolves from ome.python3_virtualenv's
    # own `{{ virtualenv_basedir }}/{{ env_name }}` chain, issue #2147).
    # Only the DEFAULTS go through the queue (and only at play setup -
    # see Play#pending_static_role_scope); the role's vars/main.yml is
    # published by the caller above, where it has always been.
    #
    # Dependencies come first, matching the order Ansible appends them
    # in; a dependency that does not resolve is skipped here rather than
    # refused, because the runtime load of the import still reports that
    # the way it always has.
    private def self.enqueue_static_import_scope(play : Play, role_dir : String, playbook_dir : String, in_flight : Set(String) = Set(String).new) : Nil
      return if in_flight.includes?(role_dir)
      in_flight.add(role_dir)
      dependency_dirs(role_dir, playbook_dir).each do |dep_dir|
        enqueue_static_import_scope(play, dep_dir, playbook_dir, in_flight)
      end
      play.pending_static_role_scope << role_dir
      in_flight.delete(role_dir)
    end

    # The role dirs a meta/main.yml names as dependencies, for
    # #enqueue_static_import_scope. Tolerant only where the runtime load
    # reports the same failure with more context: a dependency that does
    # not resolve, or an entry refused by parse_role_entry (its Origin
    # needs the source map the runtime load has and this walk does not).
    # A meta file that cannot be read or does not parse is a load-time
    # refusal for ansible and propagates from here, before any PLAY banner.
    private def self.dependency_dirs(role_dir : String, playbook_dir : String) : Array(String)
      meta_path = find_main_file(File.join(role_dir, "meta")) || File.join(role_dir, "meta", "main.yml")
      return [] of String unless File.exists?(meta_path)
      meta = meta_mapping(meta_path, role_dir)
      return [] of String unless meta
      deps = meta_dependencies(meta_path, meta)
      return [] of String unless deps
      dirs = [] of String
      deps.each do |dep|
        dep_name = begin
          parse_role_entry(dep, meta_path, nil, nil)[0]
        rescue ex
          # The entry's refusal is reported by the runtime load of the
          # dependency, with its Origin; skipping it here is the fallback.
          raise ex unless ex.is_a?(TypedRefusal) || ex.is_a?(Vault::Error)
          nil
        end
        next unless dep_name
        dir = resolve_role_dir(dep_name, playbook_dir)
        dirs << dir if dir
      end
      dirs
    end

    # Publishes the queued roles' own defaults/main.yml, in queue order,
    # once the play has been parsed - see
    # Play#pending_static_role_scope for why the write has to wait that
    # long.
    def self.flush_static_role_scope(play : Play) : Nil
      dirs = play.pending_static_role_scope
      return if dirs.empty?
      play.pending_static_role_scope = [] of String
      dirs.each do |role_dir|
        load_vars_file_main(File.join(role_dir, "defaults")).each { |key, value| play.all_role_defaults[key] = value }
        load_vars_file_origins_main(File.join(role_dir, "defaults")).each { |key, origin| play.all_role_default_origins[key] = origin }
        # vars/main.yml of a queued DEPENDENCY joins the play-wide
        # layer only when the import itself did not publish its own
        # vars_from:-specific file for this role (the preload already
        # wrote that file's values - flushing main.yml over them would
        # clobber the alt file the import named).
        next if play.static_import_vars_published_dirs.includes?(role_dir)
        load_vars_file_main(File.join(role_dir, "vars")).each { |key, value| play.all_role_vars[key] = value }
        load_vars_file_origins_main(File.join(role_dir, "vars")).each { |key, origin| play.all_role_var_origins[key] = origin }
      end
    end

    # The role-not-found message ansible reports, built from THIS binary's
    # effective roles_path (ANSIBLE_ROLES_PATH / ansible.cfg, else
    # ansible's own ~/.ansible:/usr/share:/etc/ansible defaults). The
    # wording, the search roots and the collection prefix live in
    # RoleNotFoundMessage - the one implementation every emitter shares
    # (this loader, the parse-time import_role: check and krikri-lint's
    # syntax-check). Display-only: resolve_role_dir above keeps its own
    # (superset) search order.
    #
    # `collections` is the scope the loading RoleDefinition carries - the
    # play's `collections:`, or the role's own meta/main.yml ones for a
    # task inside a role (see PlaybookParser.role_task_collections) - and
    # `dependency_declaring_dir` is set only when this load IS a
    # meta/main.yml dependency, whose reported list ansible builds through
    # the collection-aware loader instead. `effective_roles_paths` lets a
    # caller whose run has a different roles_path (krikri-lint under
    # ansible-lint's own environment) report the list ansible would.
    # `default_collection` is AnsibleCollectionConfig.default_collection -
    # real heads the reported list with it (see the Play property).
    def self.role_not_found_message(
      name : String,
      playbook_dir : String,
      collections : Array(String) = [] of String,
      dependency_declaring_dir : String? = nil,
      default_collection : String? = nil,
      effective_roles_paths : Array(String)? = nil,
    ) : String
      RoleNotFoundMessage.text(name, playbook_dir, effective_roles_paths || roles_paths,
        collections, dependency_declaring_dir, default_collection)
    end

    # Loads every entry in a play's `roles:` list (plus their meta/main.yml
    # dependencies, recursively), in order. Returns {tasks, handlers} to
    # prepend to the play (Ansible runs role tasks before the play's own
    # tasks:; pre_tasks:/post_tasks: are implemented by PlaybookParser).
    def self.load_roles(roles_yaml : Array(YAML::Any), play : Play, playbook_dir : String, source_map : YamlSourceMap? = nil, roles_prefix : String = "roles") : {Array(Task), Array(Task)}
      seen = Set(String).new
      tasks = [] of Task
      handlers = [] of Task

      roles_yaml.each_with_index do |entry, entry_index|
        # The entry's invocation vars carry their defining positions from
        # the playbook's own source map - real points a name-template
        # error inside a role PARAM at the playbook's `roles:` entry
        # (live-verified 2.19.11: `roles: [{role: e9, vars: {rp: ...}}]`
        # reports e9.yml's vars value position).
        name, entry_version, invocation_vars, invocation_tags, entry_when, invocation_origins, entry_timeout, entry_when_origin, entry_source, entry_vars, entry_params = parse_role_entry(entry, play.source_file, source_map, "#{roles_prefix}/#{entry_index}")
        before_count = tasks.size
        with_entry_no_log(play, entry, play.source_file, source_map, "#{roles_prefix}/#{entry_index}") do
          load_role(name, invocation_vars, invocation_tags, play, playbook_dir, seen, tasks, handlers, play_scope: true, role_version: entry_version, role_source: entry_source, role_when: entry_when, invocation_var_origins: invocation_origins, role_timeout: entry_timeout, dedup_vars: entry_vars, dedup_params: entry_params, role_params: entry_params)
        end
        apply_role_when(tasks, before_count, entry_when, entry_when_origin, entry.as_h?.try(&.["when"]?))
      end

      {tasks, handlers}
    end

    # Loads a single role by name (plus its meta/main.yml dependencies) -
    # used by TaskExecutor#execute_include_role for include_role:, the
    # dynamic (execution-time) counterpart to a static roles: entry. Each
    # call gets its own fresh "seen" set, so - matching include_role's
    # allow_duplicates: true default - repeated include_role calls for the
    # same role name each load it again rather than being silently
    # deduplicated the way a role listed twice under roles: would be.
    # The include's own allow_duplicates: is honored by the executor (see
    # #role_dedup_tags); it only arms the per-host tally when written false.
    def self.load_single_role(name : String, invocation_vars : Hash(String, JSON::Any), invocation_tags : Array(Tag) | Array(String), play : Play, playbook_dir : String, tasks_from : String? = nil, parent_names : Array(String) = [] of String, parent_paths : Array(String) = [] of String, parent_defaults : Hash(String, JSON::Any) = Hash(String, JSON::Any).new, parent_default_origins : Hash(String, VarOrigin) = Hash(String, VarOrigin).new, invocation_var_origins : Hash(String, VarOrigin) = Hash(String, VarOrigin).new, vars_from : String? = nil, defaults_from : String? = nil, handlers_from : String? = nil, public : Bool? = nil, allow_duplicates : Bool? = nil, dedup_via_play : Bool = false) : {Array(Task), Array(Task)}
      seen = Set(String).new
      tasks = [] of Task
      handlers = [] of Task

      tag_values = invocation_tags.map { |tag| tag.is_a?(Tag) ? tag : Tag.new(tag) }
      load_role(name, invocation_vars, tag_values, play, playbook_dir, seen, tasks, handlers, tasks_from, parent_names, parent_paths, parent_defaults, parent_default_origins, invocation_var_origins, vars_from: vars_from, defaults_from: defaults_from, handlers_from: handlers_from, role_public: public, role_allow_duplicates: allow_duplicates, dedup_via_play: dedup_via_play, dyn_public_tree: (public == true && !dedup_via_play))

      {tasks, handlers}
    end

    # A `roles:` / meta dependency entry's own `no_log:` is the parent value
    # for everything that entry pulls in.
    private def self.with_entry_no_log(play : Play, entry : YAML::Any, source_file : String?, source_map : YamlSourceMap?, path_prefix : String, &)
      saved = play.no_log_scope
      if written = entry.as_h?.try(&.["no_log"]?)
        origin = nil
        if source_file && (pos = source_map.try(&.at?("#{path_prefix}/no_log")))
          origin = {File.expand_path(source_file), pos[0], pos[1]}
        end
        play.no_log_scope = PlaybookParser.no_log_scope_for(written, origin)
      end
      begin
        yield
      ensure
        play.no_log_scope = saved
      end
    end

    # role:/name: (+ optional vars:/tags:, and Ansible also treats any
    # other top-level key as a role var - `roles: [{role: app, port: 8080}]`).
    private def self.parse_role_entry(entry : YAML::Any, origin_file : String? = nil, source_map : YamlSourceMap? = nil, path_prefix : String? = nil) : {String, String?, Hash(String, JSON::Any), Array(Tag), String?, Hash(String, VarOrigin), {Int64?, String?}, Hash(String, {String, Int32, Int32})?, String?, Hash(String, JSON::Any), Hash(String, JSON::Any)}
      if bare_name = entry.as_s?
        empty = Hash(String, JSON::Any).new
        return {bare_name, nil, empty, [] of Tag, nil, Hash(String, VarOrigin).new, {nil, nil}, nil, nil, empty, empty}
      end

      origins = Hash(String, VarOrigin).new

      # RoleInclude.load refuses anything that is neither a string nor a
      # mapping with "Invalid role definition." before the play loads
      # (rc=4, issue #2839). The old `entry.as_h` let Crystal's own cast
      # exception escape into the per-play "Failed to parse play"
      # degradation, which printed this engine's generic parser-error
      # block instead of real's specific refusal.
      hash = entry.as_h? || raise InvalidRoleDefinitionError.new(
        PlaybookParser.role_definition_error_render(entry, origin_file, source_map, path_prefix))
      # `src:` is Ansible's own `RoleRequirement` key - the SAME
      # class ansible-core uses both for a `requirements.yml` entry AND
      # for a role's `meta/main.yml` dependency, so a dependency written
      # `- src: some.role, version: v1.0.0` (copied from the galaxy-
      # requirements convention, common in real published roles) is
      # entirely normal, real syntax - not just "role"/"name". Missing
      # here meant ANY role with a `src:`-keyed meta dependency failed
      # to parse the name at all and raised, aborting the WHOLE
      # playbook parse (not just that one dependency) - found live via
      # andrewrothstein.github-release's own `meta/main.yml`
      # (`dependencies: [{src: andrewrothstein.unarchive-deps, version:
      # v1.0.9}]`), which Ansible resolves and installs fine.
      name = role_entry_name(hash, origin_file, source_map, path_prefix)

      entry_vars = Hash(String, JSON::Any).new
      # A non-mapping `vars:` on a roles: entry (or a meta/main.yml
      # dependency - both load through here) is ansible-core's own
      # playbook-load refusal: "Vars in a RoleInclude must be specified
      # as a dictionary.", rc=4, before any play banner, live-verified vs
      # 2.19.11 for both shapes (issue #815).
      refuse_non_dict_entry_vars(hash, origin_file, source_map, path_prefix)
      if vars_yaml = hash["vars"]?.try(&.as_h?)
        vars_yaml.each do |key, value|
          key_str = key.to_s
          entry_vars[key_str] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true, time_mode: :marker))
          if origin = entry_var_origin(origin_file, source_map, path_prefix, key_str, "vars")
            origins[key_str] = origin
          end
        end
      end

      # `version`/`scm` are the other two `RoleRequirement` galaxy-source
      # keys that travel alongside `src:` - dependency-RESOLUTION
      # metadata (which tag/branch/protocol to fetch from), not role
      # vars, so they must be excluded here the same way `role`/`name`
      # already are (a `version: v1.0.9` var leaking into the role's own
      # vars context, e.g. via `{{ version }}`, would be a real
      # divergence from what Ansible - which never exposes these
      # as vars either - provides). `version` is still captured (below)
      # for the dependency-dedup key: Ansible treats two dependency
      # declarations differing ONLY in their `version:` pin as two
      # distinct invocations and runs both (verified live,
      # andrewrothstein.kafka-consumer's v1.0.13-via-kafka vs
      # v1.0.12-via-openjdk unarchive-deps double run).
      reserved = {"role", "name", "src", "version", "scm", "vars", "tags", "when", "timeout", "no_log"}
      version = hash["version"]?.try(&.to_s)
      source_identity = entry_source_identity(hash)
      entry_params = Hash(String, JSON::Any).new
      hash.each do |key, value|
        key_str = key.to_s
        next if reserved.includes?(key_str)
        entry_params[key_str] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true, time_mode: :marker))
        if origin = entry_var_origin(origin_file, source_map, path_prefix, key_str, nil)
          origins[key_str] = origin
        end
      end
      # Ansible hashes a role entry's `vars:` mapping and its top-level role
      # params as two separate Role attributes, so the same effective values
      # passed one way and the other way are two distinct invocations that
      # both run; the dedup identity keeps them apart even though runtime
      # variable visibility sees one merged map (with params overriding).
      vars = entry_vars.merge(entry_params)

      # `tags:` on a role entry may be a scalar - `tags: never` is the
      # idiom real roles use on their meta/main.yml dependencies (e.g.
      # abims_sbr.sequenceserver) to keep the dependency role from running
      # on a plain no-`--tags` invocation. A scalar here used to be
      # silently dropped (only the list form was read), so the dependency
      # role's whole task tree RAN where real Ansible skips it entirely -
      # without even skip banners (tag-excluded tasks print nothing).
      tags = hash["tags"]?.try { |tags_yaml| PlaybookParser.load_tag_list(tags_yaml, origin_file, source_map, path_prefix.try { |tag_prefix| "#{tag_prefix}/tags" }) } || [] of Tag
      # A RoleDefinition is Taggable too, so real warns for a reserved
      # tag on a roles:/dependency entry at its own entry - before the
      # role's tasks are loaded (live-verified vs 2.21.6).
      if (entry_tags_yaml = hash["tags"]?) && path_prefix
        PlaybookParser.warn_reserved_tagnames(entry_tags_yaml, origin_file, source_map, "#{path_prefix}/tags")
      end

      # `when:` on a roles: entry or a meta/main.yml dependency is
      # Ansible's own RoleRequirement field - it does NOT gate the role
      # "as a whole" the way it might look; Ansible statically
      # resolves the role's tasks and combines this when: (parent
      # PREPENDED) onto EVERY one of them, same as import_role:'s own
      # when: propagation (see execute_include_role's identical fix).
      # Found via Graylog2.graylog's own `meta/main.yml` dependency on
      # lean_delivery.java (`when: graylog_install_java`, undefined -
      # Ansible skips the whole dependency's task tree; this
      # engine used to load and run it unconditionally, since neither
      # parse_role_entry nor load_role/load_meta_dependencies had any
      # notion of a `when:` on a role entry at all - it silently
      # dropped through as a role VAR named "when" instead of a gate.
      role_when = hash["when"]?.try { |cond| PlaybookParser.optional_condition_to_string(cond) }
      # Each clause's own value token, so a fact read while the role-level
      # when: evaluates reports that declaring entry as its Origin - the
      # position real's tagged value carries into every task the clause
      # was merged onto (see Task#role_when_origins). A when: LIST tags
      # every item at its own scalar token (past the `- `), not at the
      # sequence's dash, so each clause keeps its own item position.
      role_when_origins = role_when_clause_origins(origin_file, source_map, path_prefix, role_when, hash["when"]?)

      # `timeout:` on a roles: entry is a valid TASK keyword in real
      # ansible-core (live-verified vs 2.19.11: `roles: [- role: r,
      # timeout: 2]` fails every role task that runs past it) - a
      # keyword, NOT a role var, so it is reserved out of the vars bag
      # and applied to the role's tasks through load_role's ambient
      # inheritance (precedence task > block > role entry > play).
      role_timeout = PlaybookParser.parse_timeout_value(hash["timeout"]?)

      {name, version, vars, tags, role_when, origins, role_timeout, role_when_origins, source_identity, entry_vars, entry_params}
    end

    # RoleDefinition._load_role_name's rule for a roles:/dependency mapping:
    # role: wins over name: (and krikri also resolves the galaxy src: form a
    # meta/main.yml dependency may use), while a missing, empty or
    # non-string value is real's AnsibleError "role definitions must contain
    # a role name" (rc=1, before any play banner) with the entry's own
    # Origin - not the parser-error 4 a non-mapping entry gets
    # (live-verified vs 2.21.6, issue #2839). Extracted from
    # parse_role_entry to keep that method's cyclomatic complexity within
    # ameba's limit.
    private def self.role_entry_name(hash : Hash(YAML::Any, YAML::Any), origin_file : String?, source_map : YamlSourceMap?, path_prefix : String?) : String
      name = (hash["role"]? || hash["name"]? || hash["src"]?).try(&.as_s)
      return name unless name.nil? || name.empty?
      pos = path_prefix.try { |prefix| source_map.try(&.at?(prefix)) }
      raise DictRoleDefinitionError.new(PlaybookParser.origin_error_render_at(
        "role definitions must contain a role name", origin_file, source_map, pos))
    end

    # The `src:`/`scm:` identity of a roles:/dependency entry, nil when it
    # spelled neither (extracted from parse_role_entry to keep that
    # method's cyclomatic complexity within ameba's limit).
    #
    # Real Ansible turns every role-entry key that is not a RoleInclude
    # field attribute into a role PARAM, and the invocation identity it
    # deduplicates on (Role#_get_hash_dict) includes those params - so a
    # dependency declared `- src: X` is NOT the same invocation as
    # `- role: X` naming the same role, and real runs the role twice when
    # one declaring role reaches it each way (naftulikay.vagrant-base
    # depends on naftulikay.base with `src:`, and naftulikay.time depends
    # on it with `role:` - issue #2446, where krikri deduped the second run
    # away). krikri reserves `src:`/`scm:` out of the entry's vars bag, so
    # their presence and value have to travel as this separate identity
    # component for the dedup key to tell the two entries apart.
    private def self.entry_source_identity(hash : Hash(YAML::Any, YAML::Any)) : String?
      parts = [] of String
      if src = hash["src"]?
        parts << "src=#{src}"
      end
      if scm = hash["scm"]?
        parts << "scm=#{scm}"
      end
      parts.empty? ? nil : parts.join(";")
    end

    # Refuses a non-mapping `vars:` on a roles:/dependency entry the way
    # ansible-core's RoleInclude field load does (issue #815): extracted
    # from parse_role_entry to keep that method's cyclomatic complexity
    # within ameba's limit.
    private def self.refuse_non_dict_entry_vars(hash : Hash(YAML::Any, YAML::Any), origin_file : String?, source_map : YamlSourceMap?, path_prefix : String?) : Nil
      return unless (entry_vars_raw = hash["vars"]?) && !entry_vars_raw.raw.nil? && entry_vars_raw.as_h?.nil?

      message = "Vars in a RoleInclude must be specified as a dictionary."
      pos = source_map.try(&.at?("#{path_prefix}/vars")) if path_prefix
      render = if pos && origin_file
                 PlaybookParser.origin_error_render_at(message, origin_file, source_map, pos)
               else
                 "[ERROR]: #{message}\n\n"
               end
      raise PlaybookParser::NonDictVarsError.new(render)
    end

    # One roles:/dependency entry var's defining position - nil when no
    # source map is available (the origin block for such a var is then
    # omitted, never mislabeled).
    private def self.entry_var_origin(origin_file : String?, source_map : YamlSourceMap?, path_prefix : String?, key : String, sub : String?) : VarOrigin?
      return nil unless source_map && path_prefix && origin_file
      path = sub ? "#{path_prefix}/#{sub}/#{key}" : "#{path_prefix}/#{key}"
      return nil unless pos = source_map.at?(path)
      FileVarOrigin.new(File.expand_path(origin_file), pos[0], pos[1])
    end

    # The source position of each clause a roles:/dependency entry's `when:`
    # contributes, keyed by the clause text. ansible tags every list item's
    # scalar token at its own `when: [ - <item> ]` line and column, past the
    # dash (live-verified vs 2.21.6), so a list points each clause at
    # `.../when/<index>` rather than the sequence's start mark; a scalar is
    # the `.../when` value token itself. nil when no source map is available.
    private def self.role_when_clause_origins(origin_file : String?, source_map : YamlSourceMap?, path_prefix : String?, role_when : String?, when_yaml : YAML::Any?) : Hash(String, {String, Int32, Int32})?
      return nil unless role_when && source_map && path_prefix && origin_file
      path = File.expand_path(origin_file)
      if items = when_yaml.try { |yaml| PlaybookParser.condition_list_items(yaml) }
        origins = Hash(String, {String, Int32, Int32}).new
        items.each do |(idx, clause)|
          next if clause.empty?
          next unless pos = source_map.at?("#{path_prefix}/when/#{idx}")
          origins[clause] = {path, pos[0], pos[1]}
        end
        return origins unless origins.empty?
        return nil
      end
      return nil unless pos = source_map.at?("#{path_prefix}/when")
      {role_when => {path, pos[0], pos[1]}}
    end

    # Whether this load's deps/own layers join the play-wide static
    # layers: a play_scope load, or a public static import (its
    # dependencies export with it - real appends the whole tree to
    # play.roles).
    private def self.static_play_scope?(play_scope : Bool, dedup_via_play : Bool, role_public : Bool?) : Bool
      play_scope || (dedup_via_play && role_public != false)
    end

    # Whether this load publishes dynamically (include_role public:
    # true tree) - see contribute_play_scope_layers.
    private def self.dyn_public_tree?(dyn_public_tree : Bool, role_public : Bool?, dedup_via_play : Bool) : Bool
      dyn_public_tree || (role_public == true && !dedup_via_play)
    end

    # The vars a load's dedup identity is formed from - see load_role's
    # `dedup_vars` comment. Extracted to keep load_role within ameba's
    # cyclomatic-complexity limit.
    private def self.dedup_identity_vars(dedup_vars : Hash(String, JSON::Any)?, invocation_vars : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      dedup_vars || invocation_vars
    end

    # The top-level-params half of a load's dedup identity - empty when the
    # caller did not parse a role entry (include_role:/import_role: pass a
    # flat vars map already).
    private def self.dedup_identity_params(dedup_params : Hash(String, JSON::Any)?) : Hash(String, JSON::Any)
      dedup_params || Hash(String, JSON::Any).new
    end

    private def self.load_role(
      name : String,
      invocation_vars : Hash(String, JSON::Any),
      invocation_tags : Array(Tag),
      play : Play,
      playbook_dir : String,
      seen : Set(String),
      tasks : Array(Task),
      handlers : Array(Task),
      tasks_from : String? = nil,
      parent_names : Array(String) = [] of String,
      parent_paths : Array(String) = [] of String,
      parent_defaults : Hash(String, JSON::Any) = Hash(String, JSON::Any).new,
      # Origins for parent_defaults (see Task#role_default_origins) -
      # threaded through the include_role/dependency chain exactly like
      # the values themselves.
      parent_default_origins : Hash(String, VarOrigin) = Hash(String, VarOrigin).new,
      # Origins for invocation_vars.
      invocation_var_origins : Hash(String, VarOrigin) = Hash(String, VarOrigin).new,
      # The vars that form this invocation's #role_dedup_key identity, when
      # they are not `invocation_vars` itself. A meta/main.yml dependency's
      # identity is its own declared params alone: Ansible hashes
      # `Role#_get_hash_dict` -> `get_role_params()` with no dep chain, which
      # combines only this role's own `_role_params`, never the declaring
      # role's. `invocation_vars` DOES carry the declaring role's params
      # merged in (a dependency genuinely sees them, see
      # load_meta_dependencies), so deduping on it would make one shared
      # dependency reached through two parents with different params look
      # like two invocations and run twice (issue #2944).
      dedup_vars : Hash(String, JSON::Any)? = nil,
      # The entry's top-level role params for a parse_role_entry invocation -
      # ansible hashes these separately from the `vars:` mapping (see
      # parse_role_entry), so the dedup identity keeps the two components
      # apart while they still merge into invocation_vars at runtime.
      dedup_params : Hash(String, JSON::Any)? = nil,
      # This entry's own top-level role params (no vars:), and the
      # effective params inherited down a meta/main.yml dependency chain.
      # Real's get_role_params(dep_chain) combines the chain's parents
      # then this role's own, and they live at the "role params" tier.
      role_params : Hash(String, JSON::Any)? = nil,
      inherited_role_params : Hash(String, JSON::Any) = Hash(String, JSON::Any).new,
      # When non-nil, receives this role's merged defaults origins
      # (mirroring the `defaults` return value) - load_meta_dependencies
      # collects them alongside the dependency defaults.
      default_origins_out : Hash(String, VarOrigin)? = nil,
      # Whether this role's own defaults/vars join the PLAY-WIDE layers
      # every role can see (Play#all_role_defaults/#all_role_vars). True
      # for a static `roles:` entry and its meta dependencies, which
      # Ansible loads at play setup; FALSE for include_role:, whose
      # vars/defaults Ansible keeps scoped to that inclusion unless
      # it is `public: true` - contributing them here would expose them
      # to every later task in the play instead.
      play_scope : Bool = false,
      # The dependency entry's `version:` pin, when declared - part of the
      # invocation identity #role_dedup_key dedupes on (not a role var,
      # matching Ansible, which never exposes it as one).
      role_version : String? = nil,
      # The entry's `src:`/`scm:` identity, when it spelled either - also
      # part of the invocation identity #role_dedup_key dedupes on (real
      # turns them into role params; see parse_role_entry).
      role_source : String? = nil,
      role_when : String? = nil,
      # The roles:-entry's own `timeout:` keyword value {int, expr} -
      # {nil, nil} when the entry set none (the default for include_role:,
      # whose invocation has no such keyword in this engine).
      role_timeout : {Int64?, String?} = {nil, nil},
      # Set only when this load_role call IS a meta/main.yml dependency
      # load - the declaring role's own dir, for the not-found message's
      # dependency-context search list (see #role_not_found_message).
      dependency_declaring_dir : String? = nil,
      # vars_from: - loads vars/<name> instead of vars/main.yml as the
      # role's own vars, resolved like tasks_from (issue #128 found
      # krikri parsed the include_role key but discarded it). The same
      # for defaults_from: on defaults/ and handlers_from: on handlers/
      # (issue #2566).
      vars_from : String? = nil,
      defaults_from : String? = nil,
      handlers_from : String? = nil,
      # public:/allow_duplicates: as converted by the caller (nil =
      # unwritten - the role default applies). public gates the
      # play-wide layers; allow_duplicates:false arms the executor's
      # per-host dedup for this invocation's tasks.
      role_public : Bool? = nil,
      role_allow_duplicates : Bool? = nil,
      dyn_public_tree : Bool = false,
      # True only for a STATIC import_role: resolved through this
      # runtime path - its dedup identity is play-scoped (real's
      # compile_roles_handlers cache), not per-call.
      dedup_via_play : Bool = false,
      # The role dirs on THIS dependency chain still being loaded (the
      # ancestors in flight, including the declaring role) - what the
      # cycle check below tests against, NOT the seen set, so a diamond
      # (a role reachable again after its ancestors finished) keeps
      # loading while a cycle raises.
      in_flight : Set(String) = Set(String).new,
      # Tags written on an ANCESTOR role entry (the play's `roles:` entry,
      # or any meta/main.yml dependency entry between that one and this
      # role). Ansible inherits role tags down the WHOLE dependency chain -
      # Block#_get_parent_attribute extends its tags attribute with every
      # role in Role#get_dep_chain - so `tags: [never]` on a dependency
      # keeps that dependency's own dependencies from running too.
      # amtega.python depends on amtega.proxy_client with `tags: never`,
      # and proxy_client's own dependency amtega.check_platform must stay
      # out of the run as well; it used to run and failed the play with
      # its own "ubuntu distribution is not supported" (issue #2416).
      # Empty for a play-level roles: entry, which has no ancestors.
      inherited_entry_tags : Array(Tag) = [] of Tag,
    )
      # When a play-level `roles:` entry's own meta/main.yml DEPENDENCY
      # names a role that is nowhere on disk, the raise carries the
      # declaring role's dir so the message reports the dependency
      # context's own search list (ansible.legacy:-prefixed, plus the
      # declaring role's parent) instead of the play-level one (issue #12,
      # laniakea.galaxy). The render (Origin at the dependency entry inside
      # the declaring role's meta/main.yml) is attached by
      # #load_meta_dependencies, which owns that file's source map.
      #
      # The name is resolved through the play's collection scope FIRST: a
      # bare role a scoped collection ships loads from it under its
      # qualified name (real's _load_role_path), so `name` is what every
      # banner, the ansible_role_name magic var and the dedup identity
      # downstream report.
      name, role_dir = scoped_role(name, playbook_dir, play.collections, play.default_collection)
      unless role_dir
        raise RoleNotFoundError.new(role_not_found_message(name, playbook_dir, play.collections, dependency_declaring_dir, play.default_collection),
          dependency_declaring_dir: dependency_declaring_dir)
      end

      # ansible-core has no cycle check at all: Role.load recurses into
      # meta dependencies until Python's recursion limit, and the
      # resulting error aborts the whole run whatever allow_duplicates
      # says. This must sit BEFORE the seen-set dedup return below - a
      # cycle's re-entry carries the same dedup key the enclosing chain
      # added a moment ago, so dedup alone reads it as the ordinary
      # already-loaded case and silently swallows it (issue #235:
      # ngotnghet.httpd's meta/main.yml listed itself; krikri exited 0
      # with an empty play where ansible exits 1).
      raise_if_dependency_cycle(in_flight, role_dir)

      # Ansible deduplicates a role invocation by its full identity and
      # holds the collapse of a reached-again one to its run-time, per-host
      # decision (issue #320) - the seen-set bookkeeping and the
      # per-occurrence tagging that decision needs live in
      # #role_dedup_tags.
      statically_deduped, run_dedup_key, run_occurrence, run_gated = role_dedup_tags(name, role_version, role_source, dedup_identity_vars(dedup_vars, invocation_vars), dedup_identity_params(dedup_params), role_when, invocation_tags, role_dir, seen, play_scope, dependency_declaring_dir, role_allow_duplicates, play, dedup_via_play, tasks_from, vars_from, defaults_from, handlers_from)
      # A play-level `roles:` entry that is a straight duplicate of an
      # earlier identical load is the ONE place real still collapses at
      # load time: nothing in such a play would ever re-enter the role's
      # task stream at strategy time, so there is no later reach whose
      # skipping blocks could re-appear, and the dedup is silent either
      # way. A meta/main.yml dependency load reports statically_deduped
      # exactly like this but keeps loading (tagged), because real is
      # free to re-reach it and print its full skipping: block per host.
      return Hash(String, JSON::Any).new if statically_deduped && dependency_declaring_dir.nil?
      # Ansible's `role_path` magic var is always an ABSOLUTE path -
      # resolve_role_dir's own search dirs can be relative (a bare "roles"
      # search root, or a relative ANSIBLE_ROLES_PATH entry), and that
      # relative-ness was leaking straight into task.role_path below.
      # Found benchmarking linux-system-roles.timesync's own `paths:
      # ["{{ role_path }}/vars"]` first_found idiom (Ansible's own
      # convention, since role_path is documented as always-absolute):
      # resolve_first_found_root's `return path if path.starts_with?("/")`
      # early-return never fired for a relative role_path, so it went on
      # to prepend role_path a SECOND time on top of the already-
      # role_path-prefixed string Jinja had just substituted, producing
      # a doubled, nonexistent path ("./roles/x/./roles/x/vars/...") -
      # every candidate "not found", the whole lookup silently resolving
      # to "undefined" instead of the real vars file. Only reproduced
      # against a real remote host (a local/no-op connection's own
      # working directory setup happened to make the relative role_path
      # already effectively absolute-equivalent for File.exists?, masking
      # this everywhere else it's been benchmarked so far).
      role_dir = File.expand_path(role_dir)

      # ansible-core's vars/ then defaults/ load and Mapping validation at
      # role load (rc=4 whole-run refusal, issue #1129) - before meta
      # dependencies load, matching real's load order inside
      # _load_role_data. A *_from: name that resolves to no file fails
      # the role compile at that same point (issue #2566).
      raise_if_role_from_missing(role_dir, "vars", vars_from)
      validate_role_vars_dir(name, role_dir, "vars", vars_from)
      raise_if_role_from_missing(role_dir, "defaults", defaults_from)
      validate_role_vars_dir(name, role_dir, "defaults", defaults_from)

      # ansible_collection_name - only set when this role was actually
      # invoked via its full `namespace.collection.role` FQCN (a real
      # collection role, not merely a bare role name that happens to
      # contain 2+ dots - vanishingly rare in practice). A slash-
      # containing name is never an FQCR either way (live-verified vs
      # 2.19.11: AnsibleCollectionRef.is_valid_fqcr is False for
      # 'CiscoUcs.ucs/admin' and 'ns.coll.role/sub' alike - real joins
      # such names under the role search paths as plain legacy roles).
      collection_name = ansible_collection_name_for(name)

      # ansible-core's add_all_plugin_dirs(self._role_path) at Role.load:
      # every LEGACY role loaded this run (play roles, meta dependencies,
      # include_role:) contributes its filter_plugins//test_plugins//
      # library//lookup_plugins//action_plugins/ to the controller's
      # plugin search path for the rest of the run - which is how a meta
      # dependency's custom filters serve the depending role's own
      # templates (nephelaiio.plugins' sorted_get used by nephelaiio.i3)
      # and its lookup plugins the depending role's own lookups
      # (gzm55.local_id_plugin's `id` serving gzm55.local_ssh_known_hosts,
      # issue #519). Collection-hosted roles
      # are excluded, matching Ansible's own gate (the nil check lives
      # in the registrar to keep this loader's cyclomatic complexity
      # where it was).
      PythonFilterRunner.register_role_plugin_roots(role_dir, collection_name)
      # Issue #596: Ansible's callback loader imports a STATICALLY loaded
      # role's callback_plugins/*.py at role load and warns once per
      # unloadable file on stderr, before the first PLAY banner. play_scope
      # is exactly the static set here (play roles:, their meta
      # dependencies); include_role: loads are play_scope false and print
      # nothing, matching Ansible. import_role: needs its own hook - see
      # preload_static_import_role.
      PythonFilterRunner.warn_unloadable_role_callback_plugins(role_dir, collection_name) if play_scope

      # meta/main.yml dependencies run BEFORE this role's own tasks - they
      # get the SAME parent_names as the declaring role itself (not
      # extended further), matching Ansible: a dependency isn't
      # "nested inside" the declaring role's own tasks the way an
      # include_role: call is. Parent PATHS do grow by the declaring
      # role's dir (threaded below, in #load_meta_dependencies): Ansible's
      # Role.get_dep_chain() climbs `_parent_role` and ends in the
      # declaring role, so Task.get_search_path() keeps it in the file
      # search chain (live-verified vs 2.19: a task inside a dependency
      # include_vars:'ing a missing file lists the declaring role's dirs
      # right after the dependency's own - issue #297).
      #
      # This role's vars/ then defaults/ load BEFORE its dependencies do:
      # Role._load_role_data reads _role_vars, then _default_vars, then
      # meta/main.yml's dependencies (which recurse into that same order),
      # and finally its own tasks/handlers. A dependency's fatal
      # task-parse error therefore cannot pre-empt the declaring role's
      # vars-file warnings (issue #1990: sfromm.logstash's
      # defaults/main.yml duplicate keys warn first, then its
      # sfromm.elasticsearch dependency's removed `include:` aborts the
      # run).
      own_defaults, own_default_origins = load_role_entry_vars(role_dir, "defaults", defaults_from)
      own_vars, own_var_origins = load_role_own_vars(role_dir, vars_from)

      dependency_default_origins = Hash(String, VarOrigin).new
      # Ansible pushes an entry's tags down onto every task of the whole
      # dependency subtree below it (see inherited_entry_tags' comment), so
      # this role's own entry tags become its dependencies' inherited ones.
      entry_tags = (invocation_tags + inherited_entry_tags).uniq
      effective_role_params = merge_role_params(inherited_role_params, role_params)
      # The ensure pop matters for diamond-shaped graphs, where the SAME
      # in_flight set is shared by sibling chains: without it, a role
      # reached through ancestor B would look in-flight to ancestor C's
      # chain and read as a false cycle.
      begin
        in_flight.add(role_dir)
        resolved_parent_vars = own_vars.merge(invocation_vars)
        dependency_defaults = load_meta_dependencies(role_dir, play, playbook_dir, seen, tasks, handlers, parent_names, parent_paths, parent_defaults, static_play_scope?(play_scope, dedup_via_play, role_public), parent_default_origins, dependency_default_origins, in_flight, entry_tags, dyn_public_tree, resolved_parent_vars, effective_role_params)
      ensure
        in_flight.delete(role_dir)
      end

      # Ansible keeps a role's defaults visible for the rest of the
      # PLAY once that role has run, not just for tasks physically inside
      # that role's own files - a role invoked via `include_role:` from
      # inside another role's tasks (prometheus.prometheus's own `_common`
      # shared-logic role, invoked from every exporter role's own
      # configure.yml) still needs to see the CALLING role's defaults.
      # `parent_defaults` is the accumulated chain from every ancestor
      # role that led here (root-first merge order, so a NEARER ancestor's
      # default wins over a more distant one on a naming collision -
      # matches Ansible's own "later-loaded role wins" precedence for
      # defaults); this role's own defaults win over all of them. Found
      # via that exact `_common` scenario: node_exporter's own `node_
      # exporter_textfile_dir` default (defaults/main.yml) went undefined
      # the moment its own `node_exporter.service.j2` template got
      # rendered from within _common's included tasks, even though
      # Ansible keeps it in scope - `task.role_defaults` was previously
      # always just THIS role's own defaults, discarding the whole
      # ancestor chain.
      #
      # A meta/main.yml DEPENDENCY's own defaults are in scope for the
      # role that declares it, too - Ansible loads a dependency
      # first and its defaults stay visible to the dependent role, which
      # is how the extremely common "role B declares role A as a
      # dependency and then references A's defaults" shape works at all
      # (`buluma.phpmyadmin`'s own `phpmyadmin_mysql_password: "{{
      # mysql_root_password }}"` reads that name straight out of its
      # `buluma.mysql` dependency's defaults/main.yml). Only the
      # ancestor chain (`parent_defaults`, an include_role: caller) was
      # carried before, so a dependency's defaults were loaded, used for
      # that dependency's OWN tasks, and then discarded - every such
      # cross-role reference silently resolved to nothing. Lower
      # precedence than this role's own defaults, matching
      # Ansible's own dependency-then-self load order.
      defaults = parent_defaults.merge(dependency_defaults).merge(own_defaults)
      # Origins mirror the value merge above exactly, so a lookup always
      # answers for the value that actually wins (see
      # Task#role_default_origins).
      defaults_origins = parent_default_origins.merge(dependency_default_origins).merge(own_default_origins)
      role_vars, role_var_origins = overlay_invocation_vars(own_vars, own_var_origins, invocation_vars, invocation_var_origins)

      # Contribute to the play-wide layers every role can see - see
      # Play#all_role_defaults for why Ansible makes these visible
      # to roles that ran EARLIER too. Assigned in load order, so a
      # later role wins a name collision, which is what Ansible
      # answers outside any role (verified: post_tasks: sees the LAST
      # role's value for a name two roles both define).
      #
      # The layers get `own_vars`/a freshly-reloaded `own_defaults`, NOT
      # `role_vars`/`defaults` (which have `invocation_vars`/ancestor
      # defaults already merged in) - a role's own vars/main.yml and
      # defaults/main.yml genuinely stay visible play-wide, but a
      # PER-INVOCATION override (a `vars:` on this one `roles:` entry, or
      # a `meta/main.yml` dependency's own inline params, e.g.
      # `- role: dep, some_var: false`) is scoped to that ONE invocation
      # only and must not leak into every later task in the play. Found
      # via brunobenchimol.certbot_dns's own `meta/main.yml` dependency
      # (`- role: geerlingguy.certbot, certbot_auto_renew: false`,
      # overriding that value for the dependency's OWN tasks only): the
      # declaring role's own LATER task (`when: not certbot_auto_renew`,
      # relying on ITS OWN `certbot_auto_renew: true` default) saw the
      # dependency's overridden `false` instead, running when
      # Ansible correctly skipped it.
      first_contribution = !statically_deduped
      contribute_play_scope_layers(play, role_dir, own_vars, own_var_origins, static_play_scope?(play_scope, dedup_via_play, role_public) && role_public != false, first_contribution, dyn_public: dyn_public_tree?(dyn_public_tree, role_public, dedup_via_play))

      files_dir = existing_dir(File.join(role_dir, "files"))
      templates_dir = existing_dir(File.join(role_dir, "templates"))
      vars_dir = existing_dir(File.join(role_dir, "vars"))

      # Known at parse time, before facts gathering - Ansible's own
      # constraint for what import_tasks:'s own file path may reference
      # (see try_parse_import_tasks in playbook_parser/import_tasks.cr). role_vars
      # wins over defaults, matching normal precedence.
      #
      # role_path is a magic var Ansible always has available here
      # (it's just this role's own directory, known as soon as parsing
      # begins) - found via infOpen.openjdk-jre's own `import_tasks:
      # "{{ role_path }}/tasks/manage_variables.yml"`, a real, if
      # unusual, pattern for a role to make its own static-import
      # target path independent of wherever the role happens to be
      # vendored under. Without it, that path template raised
      # StaticImportUndefinedError ("'role_path' is undefined") and
      # refused to even start the play, where ansible-core
      # resolves it immediately and moves on.
      # Real's load-time get_vars(play=play, task=task) also carries the
      # play's vars/vars_files and -e/--extra-vars, so a role's static
      # import_tasks: path may reference them (`import_tasks: "{{ f
      # }}.yml"` with f a play or extra var is live-verified against
      # 2.21.6). Role defaults sit BELOW play vars, role vars above;
      # extra-vars are layered on last by try_parse_import_tasks.
      known_vars = PlaybookParser.parse_time_vars(play, playbook_dir, defaults)
      role_vars.each { |key, value| known_vars[key] = value }
      known_vars["role_path"] = JSON::Any.new(role_dir)
      # tasks_from: loads tasks/<name>.yml instead of tasks/main.yml -
      # handlers/defaults/vars still always come from their normal
      # main.yml locations regardless (matching Ansible: only the
      # entry-point TASKS file changes).
      # Ansible accepts tasks_from: with OR without the extension
      # (prometheus.prometheus's own roles write it both ways across
      # different calls - `tasks_from: install.yml` as well as bare
      # names elsewhere) - append .yml only when it's not already there.
      tasks_path = resolve_role_tasks_path(role_dir, tasks_from)
      # A *_from: name with no file behind it fails the role compile in
      # real's own order: vars/defaults above, then the role's tasks,
      # then its handlers.
      raise_if_role_from_missing(role_dir, "tasks", tasks_from)
      # The roles:-entry's own `timeout:` (a real task keyword in real
      # ansible-core) becomes the ambient default every task parsed
      # below inherits - the same save/set/parse/restore pattern
      # PlaybookParser#parse_block_task uses for block-level keywords,
      # so precedence stays task > block > role entry > play.
      saved_task_timeout = play.task_timeout
      saved_task_timeout_expr = play.task_timeout_expr
      play.task_timeout = role_timeout[0] if role_timeout[0]
      play.task_timeout_expr = role_timeout[1] if role_timeout[1]
      begin
        role_tasks = load_tasks_file(tasks_path, play, name, known_vars, role_dir, playbook_dir)
        raise_if_role_from_missing(role_dir, "handlers", handlers_from)
        role_handlers = load_tasks_file(handlers_entry_path(role_dir, handlers_from), play, name, known_vars, role_dir, playbook_dir, handler: true)
      ensure
        play.task_timeout = saved_task_timeout
        play.task_timeout_expr = saved_task_timeout_expr
      end

      # Ansible emits the reserved-name warning from
      # VariableManager.get_vars when the play runs, so a fatal load-time
      # error (e.g. the removed bare `include:` in a task) pre-empts it
      # entirely - hence the call sits after the tasks/handlers parse.
      # One key set spans both directories: defaults are merged into the
      # play's variable context before the role's own vars/ files, so
      # when both define the same reserved name only the defaults
      # occurrence warns (issue #397: adyraj.kubernetes_instance's
      # vars/main.yml `name:` stayed silent behind defaults/main.yml's).
      warn_reserved_role_vars(role_dir, defaults_from, vars_from)

      # The argument-spec "Validating arguments..." task only applies to
      # the role's own default ("main") entry point, not an arbitrary
      # tasks_from: file.
      if !tasks_from && (validation_task = load_argument_spec_validation_task(role_dir))
        role_tasks.unshift(validation_task)
      end

      Task.register_role_params(role_vars, effective_role_params)
      (role_tasks + role_handlers).each do |task|
        task.role_defaults = defaults
        task.role_vars = role_vars
        set_task_role_params(task, effective_role_params)
        task.role_default_origins = defaults_origins
        task.role_var_origins = role_var_origins
        task.role_files_dir = files_dir
        task.role_templates_dir = templates_dir
        task.role_vars_dir = vars_dir
        # include_role_dir must stay anchored to the ORIGINAL playbook's
        # own directory - Ansible's role search paths are always
        # relative to the playbook root (or configured roles_path), never
        # to whatever tasks file happens to be currently executing.
        # parse_task sets it from the file_dir of the tasks/main.yml file
        # actually being parsed here (this role's own tasks dir, e.g.
        # roles/outer_role/tasks) - correct for include_tasks:'s OWN
        # relative file: resolution, but wrong for a nested include_role:
        # task's role lookup, which then searched roles/outer_role/tasks/
        # roles/<name> instead of the real <playbook_dir>/roles/<name>.
        # Any include_role: called directly from within a role's own
        # tasks/main.yml hit this (not just role-file text loaded further
        # via include_tasks) - previously unexercised by any existing
        # test, since the only prior include_role: coverage called it
        # from a PLAY's own tasks: list, never from inside a role.
        task.include_role_kw.dir = playbook_dir
        task.role_name = name
        task.role_path = role_dir
        task.role_parent_names = parent_names
        task.role_parent_paths = parent_paths
        task.ansible_collection_name = collection_name
        task.tags = (task.tags + entry_tags).uniq
        # ...and into the inherited context as well: a roles: entry's
        # tags (and an import_role:'s, passed through the same path) are
        # a block-level push in Ansible, so they reach not just these
        # tasks but anything THEY include at run time - an
        # include_tasks: statement inside the role passes its inherited
        # context down to the file it loads (live-verified vs 2.19.11:
        # `roles: [{role: r, tags: [rtag]}]` where r include_tasks:'s an
        # untagged file - `--tags rtag` runs the inner task in real
        # Ansible; same for an import_role: with `tags: [itag]`).
        # entry_tags (not invocation_tags) so an ancestor entry's tags
        # reach a dependency's own run-time includes too.
        task.inherited_tags = (task.inherited_tags + entry_tags).uniq
      end

      tag_role_tasks_with_dedup(role_tasks, run_dedup_key, run_occurrence, run_gated)

      # A task inside a role's block:/rescue:/always: belongs to that role
      # just as much as a top-level one - real's get_name() shows
      # "role : name" for a NAMED block child in --list-tasks (and the
      # runtime executor's propagate_role_context stamps the same fields
      # on its way through blocks, so this parse-time stamping only makes
      # the listing-time view agree with what run time already produced).
      (role_tasks + role_handlers).each { |task| stamp_role_into_blocks(task, name, role_dir, parent_names, parent_paths, collection_name, run_dedup_key, run_occurrence, run_gated) }

      tasks.concat(role_tasks)
      # Real callbacks keep a duplicate dependency from registering the same
      # handler twice (metrics arc: only the first occurrence in the seen
      # scope contributes its handlers); a duplicate's tasks were
      # unreachable here before their dedup moved to run time, so this
      # guard is what keeps the play's handler list free of the identical
      # second definition a re-occurrence would otherwise append.
      append_role_handlers(handlers, role_handlers) if first_contribution

      # Returned so a DECLARING role can pick these up as its own
      # dependency defaults (see the `dependency_defaults` merge above).
      if out = default_origins_out
        defaults_origins.each { |key, origin| out[key] = origin }
      end
      defaults
    end

    # Appends a role's handlers to the play's list as ONE handler BLOCK, in
    # load order (a role's dependencies before the role itself, like
    # ansible's get_handler_blocks) - see Task#handler_block_id for why the
    # block grouping has to survive into the flat handler list.
    private def self.append_role_handlers(handlers : Array(Task), role_handlers : Array(Task)) : Nil
      block_id = (handlers.max_of?(&.handler_block_id) || 0) + 1
      role_handlers.each { |handler| handler.handler_block_id = block_id }
      handlers.concat(role_handlers)
    end

    # Publishes a first load's own vars/defaults into the play-wide layers
    # every role can see. The layers take their values from an
    # invocation's FIRST occurrence in the seen scope only - a re-occurrence (run-time-dedup candidate, issue #320) writes
    # the identical values, but load-order is "later role wins" per name,
    # so blindly re-assigning when a DIFFERENT role already loaded in
    # between would hand it a key-collision win it never had before the
    # run-time dedup existed; each occurrence's OWN tasks still carry this
    # role's full defaults/vars stack (stamped by the caller), so the
    # duplicate keeps evaluating exactly as the first one does.
    private def self.contribute_play_scope_layers(play : Play, role_dir : String, own_vars : Hash(String, JSON::Any), own_var_origins : Hash(String, VarOrigin), play_scope : Bool, first_contribution : Bool, dyn_public : Bool = false) : Nil
      return unless (play_scope || dyn_public) && first_contribution
      own_defaults = load_vars_file_main(File.join(role_dir, "defaults"))
      if dyn_public
        own_defaults.each { |key, value| play.dyn_public_defaults[key] = value }
        load_vars_file_origins_main(File.join(role_dir, "defaults")).each { |key, origin| play.dyn_public_default_origins[key] = origin }
        own_vars.each { |key, value| play.dyn_public_vars[key] = value }
        own_var_origins.each { |key, origin| play.dyn_public_var_origins[key] = origin }
      else
        own_defaults.each { |key, value| play.all_role_defaults[key] = value }
        load_vars_file_origins_main(File.join(role_dir, "defaults")).each { |key, origin| play.all_role_default_origins[key] = origin }
        own_vars.each { |key, value| play.all_role_vars[key] = value }
        own_var_origins.each { |key, origin| play.all_role_var_origins[key] = origin }
      end
    end

    # The role's vars context for THIS invocation: own vars grounded
    # first, the invocation's vars (a `vars:` on the roles: entry, or a
    # meta dependency's inline params) stacked on top - Ansible lets the
    # invocation win. The winning value's origin travels with it; an
    # invocation var with no known origin (no source map) erases the
    # vars/main.yml origin it overrides, matching the value it replaces.
    private def self.overlay_invocation_vars(own_vars : Hash(String, JSON::Any), own_var_origins : Hash(String, VarOrigin), invocation_vars : Hash(String, JSON::Any), invocation_var_origins : Hash(String, VarOrigin)) : {Hash(String, JSON::Any), Hash(String, VarOrigin)}
      role_vars = own_vars.dup
      role_var_origins = own_var_origins.dup
      invocation_vars.each do |key, value|
        role_vars[key] = value
        if (origin = invocation_var_origins[key]?)
          role_var_origins[key] = origin
        else
          role_var_origins.delete(key)
        end
      end
      {role_vars, role_var_origins}
    end

    # The collection name stamped into tasks for a role invocation - the
    # first two dot-segments of a 3+-segment FQCN, nil otherwise. A
    # slash-containing name is never an FQCR (live-verified vs 2.19.11:
    # AnsibleCollectionRef.is_valid_fqcr is False for 'CiscoUcs.ucs/admin'
    # and 'ns.coll.role/sub' alike - real joins such names under the role
    # search paths as plain legacy roles), so it never yields one.
    private def self.ansible_collection_name_for(name : String) : String?
      return nil if name.includes?('/')
      parts = name.split('.')
      parts.size >= 3 ? "#{parts[0]}.#{parts[1]}" : nil
    end

    # Copies the role binding into a task's nested block/rescue/always
    # children, recursively - the per-task stamp loop above only reaches
    # each role file's TOP-LEVEL tasks, so a named task inside a role's
    # block listed without its "role : " prefix in --list-tasks (real
    # flattens blocks in the listing and prefixes the children).
    # *run_dedup_key*/*run_occurrence* travel along because the executor's
    # per-host dependency dedup (issue #320) keys the tally per task: a
    # block: inside a dependency's task stream belongs to the SAME
    # occurrence as the block wrapper (real's had_task_run fires on the
    # CHILD's result, so the block children are what marks/reads the
    # tally), while nil when the load tagged nothing.
    private def self.stamp_role_into_blocks(task : Task, name : String, role_dir : String, parent_names : Array(String), parent_paths : Array(String), collection_name : String?, run_dedup_key : String? = nil, run_occurrence : Int64? = nil, gated : Bool = false) : Nil
      {task.block_tasks, task.rescue_tasks, task.always_tasks}.each do |group|
        group.try &.each do |nested|
          stamp_role_task(nested, name, role_dir, parent_names, parent_paths, collection_name, run_dedup_key, run_occurrence, gated)
          stamp_role_into_blocks(nested, name, role_dir, parent_names, parent_paths, collection_name, run_dedup_key, run_occurrence, gated)
        end
      end
    end

    private def self.stamp_role_task(task : Task, name : String, role_dir : String, parent_names : Array(String), parent_paths : Array(String), collection_name : String?, run_dedup_key : String? = nil, run_occurrence : Int64? = nil, gated : Bool = false) : Nil
      task.role_name = name
      task.role_path = role_dir
      task.role_parent_names = parent_names
      task.role_parent_paths = parent_paths
      task.ansible_collection_name = collection_name
      if run_dedup_key && run_occurrence
        task.role_dedup_key = run_dedup_key
        task.role_occurrence_id = run_occurrence
        task.role_dedup_gated = gated
      end
    end

    # tasks_from: loads tasks/<name>.yml instead of tasks/main.yml -
    # defaults/vars/handlers come from their own *_from: names the same
    # way, each still defaulting to its normal main.yml location.
    # Ansible accepts any of them with OR without the extension
    # (prometheus.prometheus's own roles write tasks_from: both ways
    # across different calls - `tasks_from: install.yml` as well as bare
    # names elsewhere) - append .yml only when it's not already there.
    private def self.resolve_role_tasks_path(role_dir : String, tasks_from : String?) : String
      return find_main_file(File.join(role_dir, "tasks")) || File.join(role_dir, "tasks", "main.yml") unless tasks_from
      resolve_role_from_path(role_dir, "tasks", tasks_from)
    end

    # A *_from: name against the role's own <subdir>/ directory. Real's
    # Role._load_role_yaml tries the name AS WRITTEN first and only then
    # appends .yml/.yaml/.json (`extensions.insert(0, '')` for an
    # explicit main name), so an extensionless tasks/install file wins
    # over tasks/install.yml in real - and a name carrying an extension
    # is used verbatim.
    private def self.resolve_role_from_path(role_dir : String, subdir : String, from : String) : String
      dir = File.join(role_dir, subdir)
      return File.join(dir, from) if from.ends_with?(".yml") || from.ends_with?(".yaml") || from.ends_with?(".json")

      bare = File.join(dir, from)
      return bare if File.exists?(bare)

      ext = %w[yml yaml json].find { |e| File.exists?(File.join(dir, "#{from}.#{e}")) }
      File.join(dir, "#{from}.#{ext || "yml"}")
    end

    # A role's handlers entry point: handlers_from: swaps handlers/main.yml
    # for the named file, exactly as tasks_from: does for tasks/ (issue
    # #2566). Kept out of load_role so its cyclomatic budget stays within
    # ameba's limit.
    private def self.handlers_entry_path(role_dir : String, handlers_from : String?) : String
      return resolve_role_from_path(role_dir, "handlers", handlers_from) if handlers_from
      find_main_file(File.join(role_dir, "handlers")) || File.join(role_dir, "handlers", "main.yml")
    end

    # The files a *_from: name resolves to: the named file, or - for
    # vars/defaults, whose real load passes allow_dir=True - every
    # vars-style file under a directory of that name, merged in name
    # order. Empty when the name resolves to nothing.
    private def self.role_from_entry_files(role_dir : String, subdir : String, from : String, allow_dir : Bool) : Array(String)
      path = resolve_role_from_path(role_dir, subdir, from)
      return [path] if File.file?(path)
      return main_dir_files(path) if allow_dir && Dir.exists?(path)
      [] of String
    end

    # Real's Role._load_role_yaml refusal for a *_from: name that resolves
    # to no file in *role_dir* (nil when it resolves), with the two
    # wordings real distinguishes: a name that matches nothing inside an
    # existing <subdir>/, and a role with no usable <subdir>/ at all.
    private def self.role_from_missing_reason(role_dir : String, subdir : String, from : String) : String?
      dir = File.join(role_dir, subdir)
      unless File.directory?(dir)
        return "Could not find specified file in role, its '#{subdir}/' is not usable."
      end
      allow_dir = subdir == "vars" || subdir == "defaults"
      files = role_from_entry_files(role_dir, subdir, from, allow_dir)
      files.empty? ? "Could not find specified file in role: #{subdir}/#{from}" : nil
    end

    # A DYNAMIC include_role:'s <subdir>_from: naming nothing is a load
    # failure of the role itself, so it must abort the include: real
    # raises it out of Role._load_role_yaml while compiling the role at
    # run time (see RoleFromFileMissingError).
    private def self.raise_if_role_from_missing(role_dir : String, subdir : String, from : String?) : Nil
      return unless from
      if message = role_from_missing_reason(role_dir, subdir, from)
        raise RoleFromFileMissingError.new(message)
      end
    end

    # A role's vars/defaults (values and origins): a *_from: name swaps
    # the main.yml entry point for that file, exactly as tasks_from swaps
    # the tasks entry point - Ansible loads only the named file (issue
    # #128 for vars_from:, issue #2566 for defaults_from:).
    private def self.load_role_entry_vars(role_dir : String, subdir : String, from : String?) : {Hash(String, JSON::Any), Hash(String, VarOrigin)}
      unless from
        dir = File.join(role_dir, subdir)
        return {load_vars_file_main(dir), load_vars_file_origins_main(dir)}
      end

      values = Hash(String, JSON::Any).new
      origins = Hash(String, VarOrigin).new
      role_from_entry_files(role_dir, subdir, from, allow_dir: true).each do |path|
        load_vars_file(path).each { |key, value| values[key] = value }
        vars_file_origins(path).each { |key, origin| origins[key] = origin }
      end
      {values, origins}
    end

    private def self.load_role_own_vars(role_dir : String, vars_from : String?) : {Hash(String, JSON::Any), Hash(String, VarOrigin)}
      load_role_entry_vars(role_dir, "vars", vars_from)
    end

    # The mapping a role's meta/main.yml holds, or nil when the file holds no
    # document at all (empty, `---` or only comments): ansible loads such a
    # role as if it had no meta. Any other non-mapping document is refused
    # here, at load, before a reader can trust it.
    private def self.meta_mapping(meta_path : String, role_dir : String) : YAML::Any?
      meta = cached_yaml(meta_path)
      return nil if meta.raw.nil?
      return meta if meta.as_h?
      # Raised as the generic RoleInclude refusal class: its constructor takes
      # the rendered block, which is all these refusals carry (rc=4). A
      # dedicated subclass would need RenderedError at this file's load time,
      # and playbook_parser.cr requires this file before it defines that.
      raise InvalidRoleDefinitionError.new(
        "#{ERROR_PREFIX}the 'meta/main.yml' for role #{File.basename(role_dir)} is not a dictionary\n")
    end

    # The `dependencies:` list of a meta mapping. Ansible's RoleMetadata
    # `_load_dependencies` guards with `if ds:` - Python truthiness - so
    # every falsy value (absent, null, false, 0, 0.0, "", [], {}) is no
    # dependencies, not just null. Any truthy non-list value is ansible's
    # refusal, with its Origin at the meta document's root mapping (the
    # parser error's `obj=self._ds`), not at the `dependencies:` key.
    private def self.meta_dependencies(meta_path : String, meta : YAML::Any) : Array(YAML::Any)?
      value = meta["dependencies"]?
      return nil if value.nil?
      return nil if PlaybookParser.tasks_document_falsy?(value)
      return value.as_a if value.as_a?
      message = "Expected role dependencies to be a list."
      map = cached_source_map(meta_path)
      render = PlaybookParser.origin_error_render_at(message, meta_path, map, map.at?(""))
      raise InvalidRoleDefinitionError.new(render)
    end

    # ansible-core's RoleMetadata field-attribute set (taken from the
    # installed core's RoleMetadata.fattributes, not from anything krikri
    # implements): Ansible refuses any top-level meta/main.yml key outside
    # it at role load, before any task runs, raising on the FIRST offending
    # key in document order.
    ROLE_METADATA_ATTRIBUTES = Set{
      "allow_duplicates", "any_errors_fatal", "argument_specs", "become",
      "become_exe", "become_flags", "become_method", "become_user",
      "check_mode", "collections", "connection", "debugger", "dependencies",
      "diff", "environment", "galaxy_info", "ignore_errors",
      "ignore_unreachable", "module_defaults", "name", "no_log", "port",
      "remote_user", "run_once", "throttle", "timeout", "vars",
    }

    private def self.validate_role_metadata_keys!(meta_path : String, meta_yaml : YAML::Any) : Nil
      if meta_hash = meta_yaml.as_h?
        meta_hash.each_key do |key|
          key_str = key.to_s
          next if ROLE_METADATA_ATTRIBUTES.includes?(key_str)

          message = "'#{key_str}' is not a valid attribute for a RoleMetadata"
          map = cached_source_map(meta_path)
          pos = map.at?(key_str)
          if pos && (line = pos[0]) > 0
            # The map records the VALUE position; walk back to the key's
            # own column on the same line (same walk-back
            # include_attribute_render does). A block-mapping value starts
            # on a LATER line (its first child), so the key can sit on an
            # earlier line: Ansible points the Origin at the key itself,
            # so search upward for the nearest line that opens with it.
            lines = File.read_lines(meta_path)
            key_idx = lines[line - 1]?.try(&.index("#{key_str}:"))
            if key_idx
              pos = {line, key_idx + 1}
            else
              key_line = line.downto(1).find { |line_no| lines[line_no - 1].lstrip.starts_with?("#{key_str}:") }
              if key_line
                indent = lines[key_line - 1].size - lines[key_line - 1].lstrip.size
                pos = {key_line, indent + 1}
              end
            end
          end
          render = pos ? PlaybookParser.origin_error_render_at(message, meta_path, map, pos) : nil
          raise PlaybookParser::InvalidIncludeAttributeError.new(key_str, "RoleMetadata", render)
        end
      end
    end

    # Effective role params for one load: the inherited dep-chain params
    # with this entry's own params winning (Ansible get_role_params order).
    private def self.merge_role_params(inherited : Hash(String, JSON::Any), own : Hash(String, JSON::Any)?) : Hash(String, JSON::Any)
      inherited.merge(own || Hash(String, JSON::Any).new)
    end

    private def self.set_task_role_params(task : Task, params : Hash(String, JSON::Any)) : Nil
      return if params.empty?
      task.role_params = params
    end

    # Returns the accumulated defaults of every dependency loaded (later
    # dependencies winning over earlier ones on a name collision, matching
    # Ansible's load order), for the declaring role to merge under
    # its own - see `load_role`'s `dependency_defaults` comment.
    private def self.load_meta_dependencies(role_dir : String, play : Play, playbook_dir : String, seen : Set(String), tasks : Array(Task), handlers : Array(Task), parent_names : Array(String) = [] of String, parent_paths : Array(String) = [] of String, parent_defaults : Hash(String, JSON::Any) = Hash(String, JSON::Any).new, play_scope : Bool = false, parent_default_origins : Hash(String, VarOrigin) = Hash(String, VarOrigin).new, collected_origins : Hash(String, VarOrigin) = Hash(String, VarOrigin).new, in_flight : Set(String) = Set(String).new, ancestor_entry_tags : Array(Tag) = [] of Tag, dyn_public_tree : Bool = false, parent_invocation_vars : Hash(String, JSON::Any) = Hash(String, JSON::Any).new, parent_role_params : Hash(String, JSON::Any) = Hash(String, JSON::Any).new) : Hash(String, JSON::Any)
      collected = Hash(String, JSON::Any).new
      meta_path = find_main_file(File.join(role_dir, "meta")) || File.join(role_dir, "meta", "main.yml")
      return collected unless File.exists?(meta_path)

      meta_yaml = meta_mapping(meta_path, role_dir)
      return collected unless meta_yaml
      # Ansible's DataLoader warns on duplicate mapping keys the moment it
      # LOADS a file, meta/main.yml included - a duplicate in galaxy_info
      # (mmagonde.ansible_jenkins_swarm_agent's double `license:`, issue
      # #838) warns even when the meta has no unknown keys and no
      # `dependencies:` at all, so the scan can't stay deferred to the
      # dependency loop below (the only other cached_source_map caller for
      # this file). Warns before the metadata-key validation below for the
      # same reason: the load-time warning precedes any load-time error.
      cached_source_map(meta_path)
      # Ansible validates the role's metadata (RoleMetadata's
      # _validate_attributes) BEFORE its dependencies load, so this runs
      # ahead of the dependency loop and raises on the first unknown key
      # in document order - the same whole-run refusal rc=4 Ansible does.
      validate_role_metadata_keys!(meta_path, meta_yaml)

      deps = meta_dependencies(meta_path, meta_yaml)
      return collected unless deps

      deps.each_with_index do |dep, dep_index|
        dep_name, dep_version, dep_vars, dep_tags, dep_when, dep_origins, _dep_timeout, dep_when_origin, dep_source, dep_entry_vars, dep_params = parse_role_entry(dep, meta_path, cached_source_map(meta_path), "dependencies/#{dep_index}")
        # The declaring role's params reach this dependency's variables (a
        # dependency does see them, e.g. `roles: [- role: mid, vars: {p: hello}]`
        # with mid depending on dep prints p=hello inside dep), but they are
        # NOT part of its invocation identity: ansible dedups on the
        # dependency entry's own params only, so two parents with different
        # params still collapse a shared, identically-declared dependency to
        # one run (issue #2944).
        dep_vars = parent_invocation_vars.merge(dep_vars)
        before_count = tasks.size
        dep_default_origins = Hash(String, VarOrigin).new
        # The declaring role joins the path chain (root-first, like the
        # parent_paths handed in - see load_role's dependency comment for
        # the Names-by-chain distinction and the ansible behaviour above).
        dep_defaults = begin
          with_entry_no_log(play, dep, meta_path, cached_source_map(meta_path), "dependencies/#{dep_index}") do
            load_role(dep_name, dep_vars, dep_tags, play, playbook_dir, seen, tasks, handlers, nil, parent_names, parent_paths + [role_dir], parent_defaults, parent_default_origins, dep_origins, play_scope: play_scope, role_version: dep_version, role_source: dep_source, role_when: dep_when, default_origins_out: dep_default_origins, dependency_declaring_dir: role_dir, in_flight: in_flight, inherited_entry_tags: ancestor_entry_tags, dyn_public_tree: dyn_public_tree, dedup_vars: dep_entry_vars, dedup_params: dep_params, role_params: dep_params, inherited_role_params: parent_role_params)
          end
        rescue ex : RoleNotFoundError
          # A missing DEPENDENCY reports its Origin at the dependency
          # entry inside the declaring role's own meta/main.yml (issue #12,
          # laniakea.galaxy; live-verified vs 2.19.11: both the `- role: x`
          # mapping form and the bare `- x` string form point at column 5,
          # the entry's own start). The raise site has no source context,
          # so attach the block here where the meta file's source map is
          # at hand - only when this raise is really about THIS entry
          # (a nested dependency's own not-found raise already carries its
          # declaring meta's render from the inner rescue).
          if ex.render.nil? && same_dependency_entry?(ex, role_dir) &&
             (pos = dependency_origin_pos(meta_path, dep, dep_index))
            ex.render = PlaybookParser.origin_error_render_at(
              ex.message.to_s, meta_path, cached_source_map(meta_path), pos)
          end
          raise ex
        rescue ex : RoleDependencyCycleError
          # The raise site (deep in #load_role) has no source context, so
          # point the Origin at the dependency entry that closed the
          # loop - the position Ansible's own Origin reports for this
          # error (the entry's start, live-verified vs 2.19.11). A
          # non-nil render means the raise was re-raised through from a
          # deeper dependency's meta and already carries ITS entry's
          # Origin; the innermost declaring meta wins, like Ansible's
          # recursion unwinds to the re-entry point first.
          attach_cycle_origin(ex, meta_path, dep_index)
          raise ex
        end
        apply_role_when(tasks, before_count, dep_when, dep_when_origin, dep.as_h?.try(&.["when"]?))
        # Origins mirror the value merge below exactly: a key the earlier
        # dependency already provided keeps ITS origin; a key this
        # dependency newly provides takes this dependency's (or none).
        dep_defaults.each_key do |key|
          next if collected.has_key?(key)
          if dep_default_origins.has_key?(key)
            collected_origins[key] = dep_default_origins[key]
          else
            collected_origins.delete(key)
          end
        end
        collected.merge!(dep_defaults)
      end

      collected
    end

    # Whether this not-found raise came from loading the very dependency
    # entry #load_meta_dependencies is processing - its declaring role is
    # that entry's own role. A deeper dependency's raise names ITS declaring
    # role instead, and already carries that meta file's render from the
    # inner rescue.
    private def self.same_dependency_entry?(ex : RoleNotFoundError, role_dir : String) : Bool
      declaring = ex.dependency_declaring_dir || return false
      File.expand_path(declaring) == File.expand_path(role_dir)
    end

    # The source position a missing meta/main.yml DEPENDENCY's Origin
    # points at: the bare-string entry's own scalar position, or - for the
    # `- role: x` mapping form - the name KEY's own column (the source map
    # records the VALUE position, so walk back to the key on the same
    # line, the same walk-back parse_task's static:/include-attribute
    # handling does). Nil when the map has no position for the entry -
    # the error then renders message-only.
    private def self.dependency_origin_pos(meta_path : String, dep : YAML::Any, dep_index : Int32) : {Int32, Int32}?
      map = cached_source_map(meta_path)
      prefix = "dependencies/#{dep_index}"
      if hash = dep.as_h?
        key = %w[role name src].find { |k| hash[k]? }
        return nil unless key
        pos = map.at?("#{prefix}/#{key}")
        return nil unless pos
        line = pos[0]
        src_line = line > 0 ? File.read_lines(meta_path)[line - 1]? : nil
        col = src_line.try do |src_text|
          idx = src_text.index("#{key}:")
          idx ? idx + 1 : pos[1]
        end || pos[1]
        {line, col}
      else
        map.at?(prefix)
      end
    end

    # Ansible's own Role.load catches the RecursionError its unguarded
    # recursive role loading raises and re-raises this exact message
    # (role/__init__.py) - reached both through a meta/main.yml dependency
    # cycle and through a static import_role: that statically imports the
    # role currently being expanded.
    RECURSION_LOOP_MESSAGE =
      "A recursion loop was detected with the roles specified. Make sure child roles do not have dependencies on parent roles: maximum recursion depth exceeded"

    # See the call site in #load_role for why this is not the seen-set dedup.
    private def self.raise_if_dependency_cycle(in_flight : Set(String), role_dir : String) : Nil
      return unless in_flight.includes?(File.expand_path(role_dir))
      raise RoleDependencyCycleError.new(RECURSION_LOOP_MESSAGE)
    end

    # Origin of a dependency cycle error: see the rescue site in
    # #load_meta_dependencies.
    private def self.attach_cycle_origin(ex : RoleDependencyCycleError, meta_path : String, dep_index : Int32) : Nil
      return unless ex.render.nil?
      pos = cached_source_map(meta_path).at?("dependencies/#{dep_index}")
      return unless pos
      ex.render = PlaybookParser.origin_error_render_at(
        ex.message.to_s, meta_path, cached_source_map(meta_path), pos)
    end

    # The dedup key for one role invocation: role name + its `version:`
    # pin + its `src:`/`scm:` identity + its inline vars + tags + when.
    # Ansible (ansible-core
    # 2.19.11, verified live with synthetic role graphs) deduplicates a
    # meta/dependency invocation only when this whole identity matches -
    # two declarations of the same role name that differ in ANY of these
    # both run, no matter how many times the role is reachable in one
    # dependency graph - while a genuinely identical pair still collapses
    # to a single run.
    private def self.role_dedup_key(name : String, version : String?, source : String?, vars : Hash(String, JSON::Any), params : Hash(String, JSON::Any), role_when : String?, tags : Array(Tag), from_files : Hash(String, String)? = nil) : String
      String.build do |io|
        io << name << "|version=" << (version || "")
        io << "|source=" << (source || "")
        # Ansible keeps the entry's `vars:` mapping and its top-level role
        # params as separate components of the invocation hash, so spelling
        # the same values either way makes two invocations that both run.
        io << "|vars=" << vars.keys.sort!.map { |k| "#{k}=#{vars[k]}" }.join(",")
        io << "|params=" << params.keys.sort!.map { |k| "#{k}=#{params[k]}" }.join(",")
        io << "|from=" << (from_files ? from_files.keys.sort!.map { |k| "#{k}=#{from_files[k]}" }.join(",") : "")
        # The entry's own `tags:` list, in the order written: real hashes
        # Role#tags into the identity and compares it as a list, so two
        # entries of one role that differ only in tags are two invocations
        # (both run under no --tags, and `tags: never` on one of them keeps
        # it from collapsing into the other). Inherited tags from ancestor
        # entries are NOT part of it (live-verified vs 2.21.6).
        io << "|tags=" << tags.map(&.inspect).join(",")
        io << "|when=" << (role_when || "")
      end
    end

    # The dedup state of one role load (issue #320): Ansible's own
    # decision process for a reached-again invocation, split into the
    # answers the executor needs. The identity Ansible deduplicates on is
    # the FULL invocation - name + `version:` pin + `src:`/`scm:` + inline
    # vars + tags + when, NOT the bare role name (found via
    # andrewrothstein.kafka-consumer's dependency graph, which reaches
    # andrewrothstein.unarchive-deps twice - via andrewrothstein.kafka AND
    # via andrewrothstein.openjdk - with two different `version:` pins;
    # ansible-core 2.19.11, verified live with this exact graph and with
    # synthetic same-name/different-params graphs, runs it twice while
    # deduping by name alone silently dropped the second run).
    #
    # But real's collapse is per host and run-time: a reached-again
    # identical invocation is silently skipped only when an EARLIER
    # identical invocation actually completed a non-skipped task for that
    # host (a run whose every task was skipped does NOT set
    # role._had_task_run, so the next reach still runs, printing its own
    # full skipping: block). So every load that real could later re-reach
    # loads again and tags its tasks with the identity (the dedup key + a
    # fresh occurrence id) instead of being dropped at load time, leaving
    # the actual skip to the executor's per-host tally - dependency loads
    # and play-level entry streams tag, and EVERY occurrence tags, the
    # first one so the tally learns who the owner is, every later one so
    # the executor can silently skip it (or, when every earlier task was
    # skipped, let it run through). An include_role:'s own resolved load
    # tags nothing: include_role: runs every time it is reached (its
    # default allow_duplicates semantics), whatever else got deduped
    # elsewhere - and `allow_duplicates: true` short-circuits anything
    # that could dedupe at all, so such an invocation gets no tag and can
    # never be silently skipped, whatever identity it shares with an
    # earlier occurrence.
    private def self.role_dedup_tags(
      name : String,
      role_version : String?,
      role_source : String?,
      invocation_vars : Hash(String, JSON::Any),
      invocation_params : Hash(String, JSON::Any),
      role_when : String?,
      invocation_tags : Array(Tag),
      role_dir : String,
      seen : Set(String),
      play_scope : Bool,
      dependency_declaring_dir : String?,
      role_allow_duplicates : Bool? = nil,
      play : Play? = nil,
      dedup_via_play : Bool = false,
      tasks_from : String? = nil,
      vars_from : String? = nil,
      defaults_from : String? = nil,
      handlers_from : String? = nil,
    ) : {Bool, String?, Int64?, Bool}
      from_files_key = {} of String => String
      from_files_key["tasks"] = tasks_from if tasks_from
      from_files_key["vars"] = vars_from if vars_from
      from_files_key["defaults"] = defaults_from if defaults_from
      from_files_key["handlers"] = handlers_from if handlers_from
      dedup_key = role_dedup_key(name, role_version, role_source, invocation_vars, invocation_params, role_when, invocation_tags, from_files_key.empty? ? nil : from_files_key)
      gated = false
      allow_duplicates = meta_allows_duplicates?(role_dir)
      statically_deduped = !allow_duplicates && seen.includes?(dedup_key)
      seen.add(dedup_key)
      run_dedup_key : String? = nil
      run_occurrence : Int64? = nil
      if (dependency_declaring_dir || play_scope) && !allow_duplicates
        run_dedup_key = dedup_key
        run_occurrence = next_role_occurrence_id
        gated = true
      end
      # A STATIC import_role:'s own allow_duplicates: replaces its
      # meta's for THAT occurrence (real overwrites
      # _metadata.allow_duplicates from the include - the LATEST
      # occurrence's value gates the skip), and its identity is
      # play-scoped: real's role cache key is the invocation hash, so
      # imports reached through different statements still share one
      # tally. The statically_deduped early-return must not fire for
      # them (the executor's per-host tally owns the collapse, and a
      # fully-skipped first run must let the second reach run).
      if dedup_via_play && play
        statically_deduped = false
        # Only an EXPLICIT allow_duplicates: false arms the tally for
        # this occurrence - the meta default (False in real's
        # RoleMetadata) is overwritten by EVERY include/import's own
        # value (default True), so an unwritten keyword never gates
        # (live-verified vs 2.21.6: two plain imports of one role both
        # run, while two allow_duplicates: false imports collapse).
        # Every static occurrence carries the identity (the tally
        # credits any run); only an explicit false GATES this reach.
        run_dedup_key = dedup_key
        run_occurrence = next_role_occurrence_id
        gated = role_allow_duplicates == false
      end
      {statically_deduped, run_dedup_key, run_occurrence, gated}
    end

    # Marks a load's own task stream with the run-time dedup identity -
    # the executor's per-host tally is keyed per task and real's
    # role._had_task_run fires on an individual task's result, so every
    # task belonging to the occurrence must carry the tag (a reported
    # block-child does, via stamp_role_task alongside). The load's
    # HANDLERS stay untagged: the tally only ever gates task streams, and
    # a handler is only ever notified by the tasks of the run that
    # changed, long after every occurrence's task phase is over (the
    # duplicate handler registration is kept out separately, by the
    # first_contribution guard around the caller's concat).
    private def self.tag_role_tasks_with_dedup(role_tasks : Array(Task), run_dedup_key : String?, run_occurrence : Int64?, gated : Bool = false) : Nil
      return unless run_dedup_key && run_occurrence
      role_tasks.each do |task|
        task.role_dedup_key = run_dedup_key
        task.role_occurrence_id = run_occurrence
        task.role_dedup_gated = gated
      end
    end

    # A shared dependency's own meta/main.yml `allow_duplicates: true` is
    # Ansible's escape hatch to opt out of dependency deduplication
    # entirely: with it, even two IDENTICAL invocations of the role both
    # run (probe-verified); without it (the default), only non-identical
    # invocations run more than once.
    private def self.meta_allows_duplicates?(role_dir : String) : Bool
      meta_path = find_main_file(File.join(role_dir, "meta")) || File.join(role_dir, "meta", "main.yml")
      return false unless File.exists?(meta_path)

      meta = meta_mapping(meta_path, role_dir)
      return false unless meta
      flag = meta["allow_duplicates"]?
      (flag.try(&.as_bool?) || false)
    end

    # Prepends *role_when* (parent-first, matching import_role:'s own
    # when: propagation order - see execute_include_role's identical
    # fix) onto every task newly appended to *tasks* since *before_count*
    # - i.e. every task this one role entry (and its own meta
    # dependencies, loaded recursively inside the same call) contributed.
    # A no-op when role_when is nil (the common case: no when: on this
    # entry at all).
    private def self.apply_role_when(tasks : Array(Task), before_count : Int32, role_when : String?, role_when_origins : Hash(String, {String, Int32, Int32})? = nil, role_when_yaml : YAML::Any? = nil) : Nil
      return unless role_when
      # The entry's raw when: value decides which of its clauses real
      # refuses by type rather than evaluating (see
      # Task#non_string_when_clauses); every task the entry's clause was
      # merged onto inherits that refusal with the clause itself.
      non_string_clauses = role_when_yaml.try { |yaml| PlaybookParser.non_string_condition_clauses(yaml) }
      # A when: LIST keeps each item as its own conditional (real evaluates
      # the list item by item, short-circuiting on the first false), while
      # a scalar is one clause. Each carried clause must stay its own
      # entry in when_condition_list so its recorded Origin matches the
      # item that actually read a fact.
      role_clauses = if list_items = role_when_yaml.try { |yaml| PlaybookParser.condition_list_items(yaml) }
                       clauses = list_items.map(&.[1]).reject(&.empty?)
                       clauses.empty? ? [role_when] : clauses
                     else
                       [role_when]
                     end
      (before_count...tasks.size).each do |i|
        task = tasks[i]
        # Captured BEFORE the join below overwrites when_condition: the list
        # rebuild needs the task's un-merged clauses as its own suffix.
        own_items = task.when_condition_list ||
                    (task.when_condition ? [task.when_condition.as(String)] : [] of String)
        task.when_condition = task.when_condition ? "(#{role_when}) and (#{task.when_condition})" : role_when
        # Ansible evaluates the dependency's when: before any of the task's
        # own items, so a false role when: must short-circuit before a later
        # item reads a registered-but-skipped result (e.g. `pkg.rc`). The
        # strict per-item path only looks at the list, so it needs the
        # role condition as its first item too.
        #
        # The list is rebuilt for a SCALAR-against-SCALAR merge as well, not
        # just when one side already is a list: real keeps the entry's
        # `when:` and the task's own as two SEPARATE conditionals, each one
        # compiled and rendered on its own in that order. Eliding the
        # boundary into one "(entry) and (own)" string let a clause that
        # cannot compile swallow the rest of the chain (issue #2399:
        # azavea.scala's dependency clause `| version_compare(...)` merged
        # onto a task with a valid own when: reported the TASK's when: token
        # as the failing clause and printed a deprecation block real never
        # made), and it hid the block real DOES print for a compiling first
        # clause (issue #1251) - a per-clause compile gate needs the boundary
        # to survive. Exactly the model playbook_parser's import_tasks: merge
        # builds.
        task.when_condition_list = role_clauses + own_items
        task.add_non_string_when_clauses(non_string_clauses)
        # The entry's clause belongs to the task's PARENT CHAIN in real, so
        # it also reaches the files a nested dynamic include loads - an
        # include_tasks:'d `meta: reset_connection` under a when-gated role
        # entry still warns "does not support when conditional" there (issue
        # #2498). See PlaybookParser.record_parent_chain_when.
        PlaybookParser.record_parent_chain_when([task], role_clauses, role_when_origins)
        # The clause's declaring position rides along so a fact read while
        # it evaluates reports that entry (see Task#role_when_origins).
        if role_when_origins
          merged = task.role_when_origins ||= Hash(String, {String, Int32, Int32}).new
          role_clauses.each do |clause|
            if pos = role_when_origins[clause]?
              merged[clause] = pos
            end
          end
        end
      end
    end

    # The role name real records for *name* and the dir it resolves to.
    # real's _load_role_path resolves a bare name through the loading
    # play's collection list BEFORE any roles/ root and records the
    # collection on the role, so a role a scoped collection ships loads -
    # and banners, and reports ansible_role_name - as "ns.col.<name>". The
    # two are resolved together because the qualified name must be in
    # place before anything derived from it is built.
    private def self.scoped_role(name : String, playbook_dir : String,
                                 collections : Array(String),
                                 default_collection : String?) : {String, String?}
      scoped = scoped_role_name(name, playbook_dir, collections, default_collection)
      return {scoped, resolve_role_dir(scoped, playbook_dir)} if scoped
      {name, resolve_role_dir(name, playbook_dir)}
    end

    # The name real records for *name* when one of the play's scoped
    # collections ships it. RoleDefinition._load_role_path tries the
    # collection list BEFORE any roles/ root, and _ensure_default_collection
    # heads that list with AnsibleCollectionConfig.default_collection - so a
    # bare role name on a play loaded from a collection playbook resolves
    # inside that collection, and the role it loads is NAMED
    # "ns.col.<name>" (Role#get_name, the ansible_role_name magic var and
    # every task banner say so). nil when no scoped collection ships a
    # roles/<name> dir, leaving the plain search below untouched.
    private def self.scoped_role_name(name : String, playbook_dir : String,
                                      collections : Array(String),
                                      default_collection : String?) : String?
      return nil if name.includes?('/')
      # A FQCR-shaped name is resolved as written by resolve_role_dir's own
      # collection lookup; real's _get_collection_resource_path skips the
      # collection list for one too.
      return nil if name.count('.') >= 2
      list = collections
      if default_collection && !collections.includes?(default_collection)
        list = [default_collection] + collections
      end
      list.each do |collection|
        parts = collection.split('.')
        next unless parts.size == 2
        # ansible.builtin/ansible.legacy ARE the plain search below - no
        # playbook-adjacent tree sits under those names.
        next if parts[0] == "ansible" && {"builtin", "legacy"}.includes?(parts[1])
        qualified = "#{collection}.#{name}"
        return qualified if resolve_collection_role_dir(qualified, playbook_dir)
      end
      nil
    end

    private def self.resolve_role_dir(name : String, playbook_dir : String) : String?
      # A role name containing a path separator: an absolute path (or a
      # relative path like "../common_roles/foo") is used directly, but
      # Ansible ALSO joins slash-containing names under each of its role
      # search paths like any other name (definition.py's _load_role_path
      # does os.path.join(path, role_name) for every search path,
      # slash-containing or not) - live-verified vs 2.19.11: CiscoUcs.ucs
      # (a Galaxy role whose tasks/main.yml does `include_role: name:
      # CiscoUcs.ucs/admin`, with admin/ a full sub-role dir INSIDE the
      # installed CiscoUcs.ucs checkout) resolves <basedir>/roles/
      # CiscoUcs.ucs/admin and banners `CiscoUcs.ucs/admin` /
      # `CiscoUcs.ucs/admin/timezone`, while krikri's old
      # playbook-dir-relative-only lookup failed with "the role
      # 'CiscoUcs.ucs/admin' was not found".
      if name.includes?('/')
        return name if Dir.exists?(name)
        if subdir = resolve_subdir_role_name(name, playbook_dir)
          return subdir
        end
        joined = File.join(playbook_dir, name)
        return joined if Dir.exists?(joined)
        return nil
      end

      if collection_dir = resolve_collection_role_dir(name, playbook_dir)
        return collection_dir
      end

      # _load_role_path's plain roots, in its order: the loading playbook's
      # own roles/ subtree, the configured roles_path, then that playbook's
      # directory itself. The basedir is the directory of the playbook file
      # the role belongs to - for a play loaded from an IMPORTED playbook
      # that is the imported file's dir, never the entry playbook's, so an
      # entry playbook's own roles/ is invisible here (issue #2820).
      basedir = File.expand_path(playbook_dir)
      search_dirs = [File.join(basedir, "roles", name)]
      search_dirs.concat(roles_paths.map { |base| File.join(base, name) })
      search_dirs << File.join(basedir, name)
      if found = search_dirs.find { |dir| Dir.exists?(dir) }
        return found
      end

      # Real's final fallback is unfrackpath(role_name), which resolves
      # against the process's working directory (ansible-playbook's is
      # wherever it was invoked; krikri chdirs to the entry playbook's dir).
      Dir.exists?(name) ? name : nil
    end

    # Resolves a slash-containing role name whose literal path exists under
    # no search root as a whole. The role-name prefix before the '/' is
    # resolved through the SAME machinery a bare name gets (roles: search
    # paths, ANSIBLE_ROLES_PATH, collection role dirs), and the remaining
    # segments are walked as SUBDIRECTORIES inside that role checkout -
    # each requiring the role marker file the loader itself checks
    # (tasks/main.yml, find_main_file) at the final directory. The
    # full-string join above is tried FIRST everywhere (that is what real
    # resolves); this walk only fires for the shapes real's own join would
    # miss but a prefix resolves through a non-plain search root - e.g. a
    # collection-shipped role's own sub-roles (`ns.coll.role/sub`), whose
    # checkout lives under a collections path, not under roles/.
    private def self.resolve_subdir_role_name(name : String, playbook_dir : String) : String?
      segments = name.split('/')
      roots = [File.join(File.expand_path(playbook_dir), "roles")]
      roots.concat(roles_paths)
      roots << playbook_dir

      # Real's own move first: join the WHOLE name under each search root
      # (definition.py's os.path.join(path, role_name) - real never splits
      # the name, the joined path simply happens to be the sub-role's dir).
      roots.each do |root|
        joined = File.join(root, name)
        return joined if Dir.exists?(joined)
      end

      (1...segments.size).each do |prefix_len|
        prefix = segments[0...prefix_len].join('/')
        prefix_dir = resolve_role_dir(prefix, playbook_dir)
        next unless prefix_dir

        candidate = File.join([prefix_dir] + segments[prefix_len..])
        return candidate if find_main_file(File.join(candidate, "tasks"))
      end

      nil
    end

    # Ansible's role search also checks its configured `roles_path` and
    # its own default, which is where `ansible-galaxy role install
    # <namespace>.<name>` (the standard way to fetch a plain,
    # non-collection Galaxy role) puts things by default:
    # `~/.ansible/roles:/usr/share/ansible/roles:/etc/ansible/roles`.
    #
    # `ANSIBLE_ROLES_PATH` and ansible.cfg's `[defaults] roles_path` both
    # REPLACE that default list rather than extending it, so when either
    # names paths they are the whole search path (issue #1478).
    private def self.roles_paths : Array(String)
      if configured = AnsibleConfig.roles_paths
        return configured
      end

      paths = [] of String
      paths << expand_home_path("~/.ansible/roles")
      paths << "/usr/share/ansible/roles"
      paths << "/etc/ansible/roles"

      paths
    end

    # A `namespace.collection.role_name` FQCN roles: entry (e.g.
    # `prometheus.prometheus.node_exporter`, `ansible-galaxy collection
    # install`'s own way of shipping roles, distinct from a plain Galaxy
    # role install). Ansible resolves this by searching each configured
    # collections path for
    # `ansible_collections/<namespace>/<collection>/roles/<role>` - here
    # those are the same locations Ansible checks, in its order: the
    # playbook-adjacent collections/ dir, then COLLECTIONS_PATHS (see
    # collections_paths below and AnsibleConfig.collections_paths).
    #
    # A 3+-segment name is required (namespace.collection.role) - fewer
    # dots is an ordinary bare/short role name, which must fall through to
    # the plain roles:/ search below unchanged.
    private def self.resolve_collection_role_dir(name : String, playbook_dir : String) : String?
      parts = name.split('.')
      return nil if parts.size < 3

      namespace = parts[0]
      collection = parts[1]
      role_name = parts[2..].join('.')
      relative = File.join("ansible_collections", namespace, collection, "roles", role_name)

      collections_paths(playbook_dir).each do |base|
        candidate = File.join(base, relative)
        return candidate if Dir.exists?(candidate)
      end

      nil
    end

    # Public: PluginManager's connection-plugin resolution (fix "the
    # connection plugin 'X' was not found") searches the same controller
    # collection locations for `plugins/connection/<name>.py`.
    #
    # Real ansible's collection finder puts the playbook-adjacent
    # `collections/` dir AHEAD of the configured COLLECTIONS_PATHS
    # (AnsibleCollectionConfig.playbook_paths), so a collection beside the
    # playbook shadows the same FQCN under ANSIBLE_COLLECTIONS_PATH -
    # live-verified against ansible-core 2.21.6 (issue #2010). The bare
    # `collections` entry is the same dir once krikri-playbook has
    # chdir'd into the playbook's directory.
    def self.collections_paths(playbook_dir : String = ".") : Array(String)
      paths = [File.join(playbook_dir, "collections"), "collections"]
      paths.concat(AnsibleConfig.collections_paths)
      paths
    end

    # Same logic as `BasePlugin#expand_tilde` and
    # `plugin_helpers/mysql_connection.cr#resolve_option_file_path` -
    # a leading `~` resolves to the current user's home directory,
    # otherwise the path is returned unchanged. Used for the
    # `~/.ansible/roles` default above.
    #
    # `ENV["HOME"]` MUST come first: Ansible resolves `~` with
    # `os.path.expanduser`, which consults `$HOME` before the passwd
    # entry; the two disagree whenever they are out of sync.
    private def self.expand_home_path(path : String) : String
      return path unless path.starts_with?('~')

      rest = path[1..]
      username, _, remainder = rest.partition('/')
      home = if username.empty?
               ENV["HOME"]? || System::User.find_by?(id: LibC.getuid.to_s).try(&.home_directory)
             else
               System::User.find_by?(name: username).try(&.home_directory)
             end
      return path unless home
      remainder.empty? ? home : File.join(home, remainder)
    end

    private def self.existing_dir(path : String) : String?
      Dir.exists?(path) ? path : nil
    end

    # Public: TaskExecutor#execute_include_vars loads the same shape of
    # YAML vars file that roles do, and must parse it identically
    # (including Vault decryption of individual values).
    def self.load_vars_file(path : String) : Hash(String, JSON::Any)
      result = Hash(String, JSON::Any).new
      return result unless File.exists?(path)

      yaml = cached_yaml(path)
      # ansible-core 2.19's loader warns on duplicate top-level keys in
      # every vars-style file it loads (defaults/, vars/, include_vars),
      # not just tasks/meta (issue 193: virhi.apache's defaults/main.yml).
      # The source-map cache makes each file warn at most once per run.
      # .json files go through Ansible's JSON loader path, whose
      # constructor never emits the YAML duplicate-key warning. A scan
      # failure must never break loading.
      unless path.ends_with?(".json")
        begin
          cached_source_map(path)
        rescue ex
          # Only the second read of the file can fail here (the cached_yaml
          # read above just succeeded); that is a diagnostic-only miss.
          raise ex unless ex.is_a?(IO::Error) || ex.is_a?(UnreadableFileError)
        end
      end
      if hash = yaml.as_h?
        hash.each { |key, value| result[key.to_s] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true, time_mode: :marker)) }
      elsif items = yaml.as_a?
        # ansible accepts a list of mappings as a vars file, merged in
        # order (the same shape PlaybookParser.check_vars_file_node
        # validates for vars_files:).
        items.each do |item|
          next if item.raw.nil?
          break unless item.raw.is_a?(Hash)
          item.as_h.each { |key, value| result[key.to_s] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true, time_mode: :marker)) }
        end
      end

      result
    end

    class VarsFileNotDictError < Exception
    end

    # include_vars (unlike defaults/ or vars/ loading) refuses a file whose
    # top level is anything but a mapping - e.g. a tasks-style list - with
    # "'<path>' must be stored as a dictionary/hash". An empty file is fine.
    # ansible builds that with `f"{filename!r}"`, Python's repr of the path,
    # which always quotes it (issue 1985: the role's `include_vars:
    # load-variables.yml` over a tasks-style list).
    def self.load_include_vars_file(path : String) : Hash(String, JSON::Any)
      if File.exists?(path)
        raw = cached_yaml(path).raw
        unless raw.nil? || raw.is_a?(Hash)
          raise VarsFileNotDictError.new("#{ResultDisplay.python_repr_string(path)} must be stored as a dictionary/hash")
        end
      end
      load_vars_file(path)
    end

    # A role's defaults/ or vars/ may be a single `main.<ext>` file OR a
    # `main/` directory of multiple vars-style files (same convention
    # `tasks/main/` uses), merged in sorted filename order (later files
    # win on a key collision, matching Ansible's `main/` directory load).
    # Only ONE of the two forms is ever present for a given role.
    def self.find_main_file(dir : String) : String?
      # Ansible's loader accepts .yml/.yaml/.json interchangeably for
      # every main-file lookup.
      %w[yml yaml json].each do |ext|
        candidate = File.join(dir, "main.#{ext}")
        return candidate if File.exists?(candidate)
      end
      nil
    end

    def self.load_vars_file_main(dir : String) : Hash(String, JSON::Any)
      result = Hash(String, JSON::Any).new
      role_vars_main_files(dir).each do |path|
        load_vars_file(path).each { |key, value| result[key] = value }
      end
      result
    end

    # ansible-core's `Role._load_role_data` validates each role's own vars/
    # and defaults/ entry point at role load (vars/ FIRST, then defaults/):
    # the merged top level must be a mapping (or empty) or the run refuses
    # with "The <subdir>/main.yml file for role '<name>' must contain a
    # dictionary of variables" and rc=4 before any play output (issue
    # #1129: CSCfi.sssd ships an INI-shaped defaults/main.yml that YAML
    # folds into a single string; this engine silently loaded it as an
    # empty defaults hash and ran the role to completion instead). Called
    # in load_role BEFORE meta dependencies load, matching real's
    # vars -> defaults -> metadata/dependencies order - a role that is
    # both bad itself and depends on a bad role reports ITS OWN file.
    # vars_from: swaps the vars/ entry file the same way it swaps the
    # loaded vars (issue #128); the dir-of-files form merges each file's
    # data, where a truthy non-mapping REPLACES the accumulated value -
    # so the LAST non-empty file decides dict-ness, and that is the only
    # thing ansible's Mapping check ever sees. Python truthiness gates
    # every assignment: nil and empty containers/strings are skipped.
    def self.validate_role_vars_dir(role_name : String, role_dir : String, subdir : String, from : String? = nil) : Nil
      last_data = last_non_empty_vars_data(role_vars_entry_files(role_dir, subdir, from))
      return if last_data.nil? || last_data.is_a?(Hash)

      # real reports the role's SHORT name here even for a collection
      # role - RoleInclude splits the FQCN into _role_name/_role_collection
      # at resolution, and the message only formats _role_name
      # (live-verified vs 2.21.6: `testcoll.coll.badr` reports 'badr').
      display_name = if collection_name = ansible_collection_name_for(role_name)
                       role_name[(collection_name.size + 1)..]
                     else
                       role_name
                     end
      raise RoleVarsNotDictError.new(
        "[ERROR]: The #{subdir}/main.yml file for role '#{display_name}' must contain a dictionary of variables\n")
    end

    # The vars-style entry files ansible's `_load_role_yaml(subdir, allow_dir:
    # true)` reads for a role: a *_from: name selects that file (or a
    # directory of that name), the single main.* form exactly one, and the
    # main/ directory form every vars-style file inside it (recursively -
    # see main_dir_files).
    private def self.role_vars_entry_files(role_dir : String, subdir : String, from : String?) : Array(String)
      if from
        role_from_entry_files(role_dir, subdir, from, allow_dir: true)
      else
        role_vars_main_files(File.join(role_dir, subdir))
      end
    end

    # ansible's `find_vars_files` for a role's vars/ or defaults/: the single
    # main.<ext> file wins when present (a `main/` directory beside it is
    # ignored), otherwise `main` itself may be an extensionless file, and
    # otherwise every vars-style file under the main/ directory.
    private def self.role_vars_main_files(dir : String) : Array(String)
      if found = find_main_file(dir)
        return [found]
      end

      main_path = File.join(dir, "main")
      if File.file?(main_path)
        [main_path]
      else
        main_dir_files(main_path)
      end
    end

    # ansible's `DataLoader._get_dir_vars_files`: every file under a role's
    # defaults/main/ (or vars/main/) whose extension is empty, .yml, .yaml
    # or .json, walked RECURSIVELY in sorted name order - a subdirectory is
    # descended into in its sorted position rather than after the files, so
    # merge order matches real ansible when two nested files set one key.
    # Hidden (leading '.') and editor-backup ('~'-suffixed) entries are
    # skipped. Issue #1606: dorancemc.ansible_nagioscore keeps its defaults
    # in defaults/main/nagios/vars.yaml and defaults/main/nrdp/vars.yaml, so
    # a non-recursive glob left `install_pnp4nagios` undefined and the
    # role's own `when: install_pnp4nagios | bool` failed where real
    # ansible resolved the default and carried on.
    private def self.main_dir_files(main_dir : String) : Array(String)
      return [] of String unless Dir.exists?(main_dir)

      result = [] of String
      Dir.children(main_dir).sort.each do |name|
        next if name.starts_with?('.') || name.ends_with?('~')

        full_path = File.join(main_dir, name)
        ext = File.extname(name)
        if File.directory?(full_path)
          # ansible only descends when splitext() found no extension at all,
          # so a directory named `nagios.d/` is skipped, not walked.
          result.concat(main_dir_files(full_path)) if ext.empty?
        elsif File.file?(full_path) && (ext.empty? || {".yml", ".yaml", ".json"}.includes?(ext))
          result << full_path
        end
      end
      result
    end

    # The LAST file's parsed top level that Python would call truthy - nil
    # when none is. A truthy non-mapping REPLACES the accumulated merge
    # value in ansible's dir-of-files loading, so the last non-empty file
    # decides dict-ness, and that is the only thing the Mapping check ever
    # sees. Empty containers/strings are falsy in Python, exactly like nil.
    private def self.last_non_empty_vars_data(files : Array(String)) : YAML::Any::Type?
      last_data = nil
      files.each do |file_path|
        raw = cached_yaml(file_path).raw
        next if raw.nil? || (raw.is_a?(String) && raw.empty?) || (raw.is_a?(Array) && raw.empty?) || (raw.is_a?(Hash) && raw.empty?)
        last_data = raw
      end
      last_data
    end

    # Origins for #load_vars_file_main's result - same file discovery,
    # same merge order, so a lookup answers for the value that wins.
    private def self.load_vars_file_origins_main(dir : String) : Hash(String, VarOrigin)
      result = Hash(String, VarOrigin).new
      role_vars_main_files(dir).each do |path|
        vars_file_origins(path).each { |key, origin| result[key] = origin }
      end
      result
    end

    # Reserved-name warnings for a role's defaults/ and vars/ directories:
    # ansible-core 2.19 warns for a reserved name at the TOP LEVEL of
    # every vars-style file the role loads (single main.* or a main/
    # directory of files), at role load time - before the PLAY banner for
    # a play-level role, at the include point for include_role (both
    # paths go through load_role, so this one call site covers
    # dependencies too). Same file discovery as load_vars_file_main so
    # the Origin always names a file Ansible would actually have read.
    # The warning fires once per KEY per role, not once per file: the
    # merged variable context keeps the tag of the file that first
    # introduced the key, and defaults/ is read before vars/ (issue
    # #397), so a key both files define warns with the defaults Origin
    # only.
    private def self.warn_reserved_role_vars(role_dir : String, defaults_from : String?, vars_from : String?) : Nil
      warned_keys = Set(String).new
      {
        {"defaults", defaults_from},
        {"vars", vars_from},
      }.each do |entry|
        files = role_vars_entry_files(role_dir, entry[0], entry[1])
        files.each do |path|
          keys = cached_yaml(path).as_h?.try(&.keys.map(&.to_s)) || next
          PlaybookParser.warn_reserved_toplevel_vars(path, keys, warned_keys)
        end
      end
    end

    # Origins for one vars-style YAML file's top-level keys (the keys come
    # from the same cached_yaml parse load_vars_file uses).
    private def self.vars_file_origins(path : String) : Hash(String, VarOrigin)
      keys = cached_yaml(path).as_h?.try(&.keys.map(&.to_s)) || [] of String
      VarOrigin.vars_file_origins(path, keys)
    rescue ex
      # Origins are best-effort for a lookup: a file the load itself
      # refuses or cannot read is reported by that load, which runs first.
      raise ex unless ex.is_a?(TypedRefusal) || ex.is_a?(IO::Error)
      Hash(String, VarOrigin).new
    end

    # Ansible accepts .yml/.yaml/.json for argument_specs (same extension
    # list as find_main_file), in that order, and does NOT combine them
    # or consult meta/main when one exists - only when none of the three
    # exists do the specs come from the meta main file's argument_specs:
    # key (stephdewit.sshca ships meta/argument_specs.yaml, issue #638).
    def self.argument_spec_file(role_dir : String) : String?
      meta_dir = File.join(role_dir, "meta")
      %w[argument_specs.yml argument_specs.yaml argument_specs.json].each do |name|
        candidate = File.join(meta_dir, name)
        return candidate if File.exists?(candidate)
      end
      find_main_file(meta_dir) || File.join(meta_dir, "main.yml")
    end

    # Ansible auto-inserts a "Validating arguments against arg spec"
    # task as the first task of any role that ships argument specs
    # (verified against ansible-playbook: exact banner text
    # "Validating arguments against arg spec 'main' - <short_description>"),
    # checking the role's effective vars against the "main" entry point's
    # declared options before any of the role's own tasks run. Only "main"
    # is synthesized here (the implicit entry point for a roles:/
    # include_role: without tasks_from: - the only form this codebase
    # supports for role invocation in the first place).
    private def self.load_argument_spec_validation_task(role_dir : String) : Task?
      spec_path = argument_spec_file(role_dir)
      return nil unless spec_path && File.exists?(spec_path)

      yaml = cached_yaml(spec_path)
      # An empty argument_specs file declares no entry points (real runs the
      # role without a validation task, live-verified vs 2.21.6).
      return nil if yaml.raw.nil?
      main_spec = yaml["argument_specs"]?.try(&.["main"]?)
      return nil unless main_spec
      main_spec_hash = main_spec.as_h?
      return nil unless main_spec_hash && !main_spec_hash.empty?

      options = Hash(String, JSON::Any).new
      non_dict_type : String? = nil
      raw_non_dict_options : String? = nil
      if options_value = main_spec["options"]?
        if options_yaml = options_value.as_h?
          options_yaml.each { |key, value| options[key.to_s] = Vault.yaml_value_to_json(value) }
        else
          non_dict_type = role_arg_spec_value_type_name(options_value)
          raw_non_dict_options = Vault.yaml_value_to_json(options_value).to_json
        end
      end

      short_description = main_spec["short_description"]?.try(&.as_s?)
      name = short_description ? "Validating arguments against arg spec 'main' - #{short_description}" : "Validating arguments against arg spec 'main'"

      task = Task.new(name, Task::VALIDATE_ARGUMENT_SPEC_MODULE)
      # Ansible's auto-inserted validator is a named task, so its listing
      # entry carries the "role : " prefix like every sibling task - mark
      # it explicit or --list-tasks prints the bare name unprefixed.
      task.has_explicit_name = true
      # Real banners this task's name verbatim (never templated - the name
      # is built in Python, not YAML, so 2.19 never trusts it as a
      # template; see Task#validate_argument_spec_auto_name).
      task.validate_argument_spec_kw.c_auto_name = true
      task.validate_argument_spec_kw.c_options = options
      task.validate_argument_spec_kw.c_non_dict_type = non_dict_type if non_dict_type
      task.validate_argument_spec_kw.c_raw_options = raw_non_dict_options if raw_non_dict_options
      task
    end

    private def self.role_arg_spec_value_type_name(yaml : YAML::Any) : String
      case Vault.yaml_value_to_json(yaml).raw
      when Nil     then "NoneType"
      when Bool    then "bool"
      when Int64   then "#{PlaybookParser::DATATAG_PREFIX}_AnsibleTaggedInt"
      when Float64 then "#{PlaybookParser::DATATAG_PREFIX}_AnsibleTaggedFloat"
      when Array   then "#{PlaybookParser::DATATAG_PREFIX}_AnsibleTaggedList"
      when Hash    then "#{PlaybookParser::DATATAG_PREFIX}_AnsibleTaggedDict"
      else              "#{PlaybookParser::DATATAG_PREFIX}_AnsibleTaggedStr"
      end
    end

    private def self.load_tasks_file(path : String, play : Play, role_name : String, known_vars : Hash(String, JSON::Any)? = nil, role_dir : String? = nil, playbook_dir : String? = nil, handler : Bool = false) : Array(Task)
      return [] of Task unless File.exists?(path)

      yaml = cached_yaml(path)
      task_list = yaml.as_a?
      unless task_list
        # Real only skips a FALSY document (Role._load_role_data's
        # `if task_data:` - an empty file/list/mapping, false, 0, "");
        # anything else goes to load_list_of_blocks, whose assertion it
        # wraps into the "must contain a list of tasks" parser error that
        # refuses the whole run. Returning [] here made a role with a
        # scalar tasks file look like it had run cleanly.
        return [] of Task if PlaybookParser.tasks_document_falsy?(yaml)
        raise RoleTasksNotListError.new(
          PlaybookParser.tasks_document_not_list_render(
            PlaybookParser.role_tasks_not_list_message(role_name, handler, yaml),
            path, yaml, cached_source_map(path)))
      end

      # role_dir is this role's own root - PythonModuleRunner's role
      # `library/` search root, threaded through so the parse-time
      # unimplemented-module hard-stop finds a role-private module
      # source exactly where the executor later will.
      # playbook_dir makes a static import_role: inside the role report
      # ansible's playbook-basedir search list, not the tasks/ dir's.
      # A role that declares no meta/main.yml `collections:` still gets an
      # EMPTY list here, not nil: ansible resets a role's collection scope
      # to its own declaration rather than inheriting the play's, so a
      # not-found search list inside a meta-less role carries no prefix
      # even when the play sets `collections:` (live-verified vs 2.21.6) -
      # nil must keep meaning "not inside a role at all".
      saved = play.role_meta_collections
      play.role_meta_collections = (role_meta_collections(role_dir) || [] of String) if role_dir
      begin
        PlaybookParser.parse_tasks(task_list, play, "task in #{path}", File.dirname(path), known_vars, role_dir, playbook_dir, path, cached_source_map(path), handler: handler)
      ensure
        play.role_meta_collections = saved
      end
    end

    private def self.role_meta_collections(role_dir : String) : Array(String)?
      meta_path = find_main_file(File.join(role_dir, "meta")) || File.join(role_dir, "meta", "main.yml")
      return nil unless File.exists?(meta_path)
      meta = meta_mapping(meta_path, role_dir)
      return nil unless meta
      list = meta["collections"]?.try(&.as_a?)
      return nil unless list && !list.empty?
      list.compact_map(&.as_s?)
    end
  end
end
