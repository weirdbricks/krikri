require "json"
require "./expression_failure"
require "./lookups/lookup_failure_origin"
require "./bigint_json"
require "./spawn_error"
require "./controller_python"
require "./collection_index"
require "./plugin_helpers/python_lib_gate"
require "./lookup_load_failure"
# run_wrapper funnels the load's controller-context deprecations through
# ResultDisplay.emit_core_deprecation (run-wide dedup plus the one-time
# "deprecation_warnings=False" hint) - a leaf-file require, so a compile
# that pulls only this file still defines the constant.
require "./task_executor/result_display"

# Runner for role-local custom LOOKUP plugins - a role's own
# `lookup_plugins/*.py` (and the playbook-adjacent `lookup_plugins/`),
# the lookup-side twin of PythonFilterRunner's `filter_plugins/*.py`
# support. Ansible loads a role's own `lookup_plugins/` directory
# on the CONTROLLER the same way it loads role-private
# `filter_plugins/`: a plugin file exposing a `LookupModule` class
# subclassing `ansible.plugins.lookup.LookupBase`, whose `run(terms,
# variables, **kwargs)` method returns the result list (e.g.
# manala.environment's `manala_environment_files`,
# manala.accounts's `manala_accounts_users_authorized_keys`). Before
# this, `lookup('x', ...)`/`query('x', ...)` for such a name silently
# fell through ExpressionEvaluator's "undefined" fallback - which
# `evaluate_query` collapses to an empty list, so a
# `loop: "{{ query(...) }}"` iterated ZERO times and the whole task
# vanished from the run where ansible-playbook executes it once
# per result item.
#
# Unlike a module, a lookup runs controller-side during Jinja2 template
# rendering - there is nothing to upload to a target. The runner
# instead delegates to the CONTROLLER's own python3 (the same
# interpreter Ansible itself needs on the controller): a small
# wrapper script is fed the plugin source paths plus the call as JSON
# on stdin, imports the plugin file, finds its `LookupModule` class,
# instantiates it with the loader/templar Ansible's own loader passes
# (the Templar built over the play variables when the real `ansible`
# package is importable, lazily so plugins that never touch it pay
# nothing), and invokes `run` with the resolved terms/kwargs plus the
# current task vars as the `variables` dict - printed
# back as a JSON-encoded result. Nothing runs unless a
# `lookup_plugins/<name>.py` source actually exists for the current
# role/playbook. A plugin that RAN and raised fails the task with its own
# error, like real; the cases that degrade to the caller's "undefined"
# fallback are no python3 at all, a plugin whose imports need more of the
# `ansible` package than the built-in stand-in provides (see WRAPPER), and
# a `LookupModule` that does not subclass LookupBase - so roles WITHOUT custom lookup
# plugins (the overwhelming majority) behave bit-for-bit identically.
#
# Scoped to role-private `lookup_plugins/` directories, the
# playbook-adjacent `lookup_plugins/`, the `lookup_plugins/` of every
# role loaded this run, Ansible's configured lookup directories, and
# installed/playbook-adjacent collection lookup plugins reached by
# their FQCN or a bare name redirected to one (issue #3553: the
# kubernetes.core.k8s lookup used to fall through to the undefined
# sentinel because no source lookup ever visited
# `ansible_collections/<ns>/<coll>/plugins/lookup/`).
module Krikri
  module PythonLookupRunner
    extend self

    # Raised when a lookup invocation fails after the plugin was found
    # and dispatched (a Python exception inside `run`, an unparseable
    # wrapper response). Callers surface it as a real lookup failure
    # (Ansible fails the task with the plugin's own error) - it is
    # never an "unknown lookup" condition.
    class LookupError < Krikri::ExpressionFailure
      include LookupFailureOrigin

      # The plugin's wrapped exception text when ansible's chain shows it
      # as its own innermost stanza (ini's rejected `type`, issue #2748).
      property cause_record : String?

      # The Jinja engine wraps any exception a registered function raises
      # into a TemplateError, dropping the LookupError's cause_record.
      # Stash it per fiber as the lookup leaves the engine and hand it to
      # the TemplateError -> LookupPluginError conversion (issue #3630).
      @@engine_cause_records = Hash(Fiber, String).new

      def self.reset_engine_cause : Nil
        @@engine_cause_records.delete(Fiber.current)
      end

      def self.record_engine_cause(record : String?) : Nil
        return unless record
        @@engine_cause_records[Fiber.current] = record
      end

      def self.take_engine_cause : String?
        @@engine_cause_records.delete(Fiber.current)
      end
    end

    # The wrapper's response kind when the controller python3 cannot
    # import the `ansible` package at all - the plugin file itself
    # (which imports LookupBase at its top level) could never load
    # either, so the whole mechanism is unavailable and the caller
    # keeps the old "unknown lookup" behavior.
    UNAVAILABLE_KIND = "unavailable"

    # A `lookup_plugins/<name>.py` source for *name*, searched in the
    # role's own `lookup_plugins/` first, then the playbook-adjacent
    # one, then the lookup_plugins/ of every role LOADED this run
    # (Ansible's add_all_plugin_dirs at Role.load - a meta dependency's
    # lookup plugin stays reachable from the depending role's own
    # tasks, which is how gzm55.local_id_plugin's `id` served
    # gzm55.local_ssh_known_hosts, issue #519; same nearest-first
    # convention as PythonFilterRunner#find_sources), and finally
    # Ansible's CONFIGURED lookup directories (see configured_roots).
    # Unlike filters - whose names come from each FilterModule's
    # `filters()` dict - Ansible's plugin loader derives a lookup
    # plugin's name from its FILE NAME, so no Python introspection (and
    # no mtime cache) is needed here: `lookup_plugins/
    # manala_environment_files.py` IS the `manala_environment_files`
    # lookup, whatever class it declares.
    def find_source(name : String, role_path : String?, playbook_dir : String?) : String?
      [role_path, playbook_dir].each do |root|
        next unless root && !root.empty?
        path = File.join(root, "lookup_plugins", "#{name}.py")
        return path if File.file?(path)
      end
      PythonFilterRunner.loaded_role_roots("lookup_plugins").each do |root|
        path = File.join(root, "#{name}.py")
        return path if File.file?(path)
      end
      configured_roots.each do |root|
        path = File.join(root, "#{name}.py")
        return path if File.file?(path)
      end
      collection_lookup_source(name, playbook_dir)
    end

    # A collection lookup plugin's file, resolved through the canonical
    # FQCN real's loader would use. The playbook-adjacent
    # `collections/ansible_collections` tree is play input and comes
    # before the controller's configured collection roots, the same
    # precedence real's collection loader gives it.
    private def collection_lookup_source(name : String, playbook_dir : String?) : String?
      return nil unless fqcn = CollectionIndex.lookup_plugin_fqcn(name)
      parts = fqcn.split('.')
      return nil if parts.size < 3
      namespace, collection = parts[0], parts[1]
      leaf = parts[2..].join('.')
      nested = parts[2..].join(File::SEPARATOR)
      collection_lookup_trees(playbook_dir).each do |tree|
        dir = File.join(tree, namespace, collection, "plugins", "lookup")
        path = File.join(dir, "#{leaf}.py")
        return path if File.file?(path)
        nested_path = File.join(dir, "#{nested}.py")
        return nested_path if nested_path != path && File.file?(nested_path)
      end
      nil
    end

    # Directories that CONTAIN an `ansible_collections/` tree where a
    # collection lookup plugin may live. A configured root may already
    # point at the `ansible_collections` directory itself.
    private def collection_lookup_trees(playbook_dir : String?) : Array(String)
      trees = [] of String
      if playbook_dir && !playbook_dir.empty?
        trees << File.join(playbook_dir, "collections", "ansible_collections")
      end
      CollectionIndex.roots.each do |root|
        trimmed = root.chomp('/')
        trees << (File.basename(trimmed) == "ansible_collections" ? trimmed : File.join(trimmed, "ansible_collections"))
      end
      trees.uniq
    end

    # The controller collection roots as Python sys.path entries: a root
    # containing `ansible_collections/` is used as-is, while one pointing
    # AT the tree contributes its parent (Python imports
    # `ansible_collections.ns.coll...` from the parent).
    def collection_python_paths : Array(String)
      paths = CollectionIndex.roots.flat_map do |root|
        trimmed = root.chomp('/')
        File.basename(trimmed) == "ansible_collections" ? [File.dirname(trimmed)] : [trimmed]
      end
      paths.uniq!
      paths
    end

    # Ansible's configured lookup plugin directories, searched LAST (its
    # loader puts the role/playbook `_extra_dirs` ahead of the configured
    # paths). See PythonFilterRunner#configured_roots for the shared
    # ANSIBLE_<TYPE>_PLUGINS / ANSIBLE_HOME rules.
    def configured_roots : Array(String)
      PythonFilterRunner.configured_roots("lookup", "ANSIBLE_LOOKUP_PLUGINS")
    end

    # The CONTROLLER's own python3 - the interpreter Ansible needs
    # on the controller anyway (same detection pattern as
    # PythonFilterRunner#python_executable).
    def python_executable : String?
      ControllerPython.executable
    end

    # Where the spawn-failure warning goes - STDERR in production,
    # replaceable so a spec can capture the text without touching the
    # process's STDERR (same pattern as PythonFilterRunner's).
    class_property warning_sink : IO = STDERR

    # ansible's loader constructs community.hashi_vault's lookup, which
    # raises without `hvac`, so that is a LOAD failure: errors= cannot
    # rescue it. On a controller without ansible the wrapper cannot import
    # this plugin at all, hence this probe (the host whose Python is named is
    # the controller itself). Callers ask only when the plugin file exists;
    # without it the answer is the ordinary "was not found".
    def hashi_vault_load_failure(name : String?, python : String? = python_executable) : String?
      return nil unless name && name.in?("hashi_vault", "community.hashi_vault.hashi_vault")
      return nil unless python
      process = begin
        Krikri.simulated_python_spawn_failure
        Process.new(python, ["-c", "import hvac"],
          output: Process::Redirect::Close, error: Process::Redirect::Close)
      rescue File::Error
        # A vanished interpreter (the find_executable probe's answer went
        # stale) keeps the silent nil, matching LocalExecutor's #704
        # carve-out for a bad executable.
        return nil
      rescue ex
        # A spawn failure here used to be indistinguishable from "cannot
        # determine" and the lookup then failed as a plain "was not
        # found" - put the spawn error text on stderr so the real cause
        # shows in the run's log. The return value stays nil: the probe's
        # verdict is unchanged.
        raise SpawnError.new("Failed to spawn process: #{ex.message}")
      end
      status = process.wait
      return nil if status.success?
      "The lookup plugin '#{name}' failed to load: #{Krikri.missing_required_lib_message("hvac", python)}"
    rescue ex : SpawnError
      warning_sink.puts "[WARNING]: Lookup plugin '#{name}' availability probe failed: #{ex.message}"
      nil
    rescue File::Error
      nil
    rescue
      nil
    end

    # Invokes the `LookupModule` from the plugin source for *name* with
    # the resolved *terms*/*kwargs* and the current task *variables*
    # (Ansible passes its own vars dict, which conventionally
    # carries an `omit` key - see expression_evaluator's call site),
    # returning the structured result list. Raises LookupError when the
    # invocation fails (callers degrade to "undefined" only when the
    # mechanism itself is unavailable - a dispatched failure is a real
    # lookup error).
    def call_lookup(name : String, source : String, terms : Array(JSON::Any),
                    variables : Hash(String, JSON::Any), kwargs : Hash(String, JSON::Any)) : JSON::Any
      call_lookup_result(name, source, terms, variables, kwargs).value
    end

    # A dispatched plugin call's result plus what the plugin actually
    # returned: ansible's templating layer accepts only a Sequence there
    # (is_sequence excludes str/bytes) and fails the task with the value's
    # own type otherwise. The JSON-transported value cannot carry that
    # distinction itself (a set or bytes arrives as list/str), so the
    # wrapper reports it alongside the result.
    record LookupOutcome,
      value : JSON::Any,
      sequence : Bool,
      type_repr : String

    # The paths, inside `variables`, of the strings a plugin's Templar may
    # render: author text that holds a Jinja marker. Registered results,
    # facts, set_fact values and `!unsafe` text are data - rendering them
    # would let a managed host run lookups on the controller - so they are
    # left out, and the wrapper leaves every string it is not told about
    # untrusted. Terms and options are never listed: krikri has already
    # templated them, so a marker still in one is data too.
    private def trusted_variable_paths(variables : Hash(String, JSON::Any)) : Array(Array(JSON::Any))
      found = [] of Array(JSON::Any)
      host_name = VarSubstitutor.host_from_vars(variables)
      variables.each do |name, value|
        path = [JSON::Any.new(name)]
        case name
        when "hostvars"
          value.as_h?.try &.each do |other_host, host_vars|
            host_vars.as_h?.try &.each do |key, item|
              collect_trusted_paths(item, path + [JSON::Any.new(other_host), JSON::Any.new(key)], other_host, key, found)
            end
          end
        when "vars"
          value.as_h?.try &.each do |key, item|
            collect_trusted_paths(item, path + [JSON::Any.new(key)], host_name, key, found)
          end
        else
          collect_trusted_paths(value, path, host_name, name, found)
        end
      end
      found
    end

    private def collect_trusted_paths(value : JSON::Any, path : Array(JSON::Any), host_name : String?, owner : String,
                                      found : Array(Array(JSON::Any))) : Nil
      case raw = value.raw
      when String
        found << path if Krikri.templated_text?(raw) && !untrusted_text?(raw, host_name, owner)
      when Array
        raw.each_with_index { |item, index| collect_trusted_paths(item, path + [JSON::Any.new(index.to_i64)], host_name, owner, found) }
      when Hash
        raw.each { |key, item| collect_trusted_paths(item, path + [JSON::Any.new(key)], host_name, owner, found) }
      end
    end

    private def untrusted_text?(raw : String, host_name : String?, owner : String) : Bool
      return true if VarSubstitutor.resolved_var_name?(host_name, owner)
      return true if UnsafeValues.unsafe_for?(owner, raw, VarSubstitutor.published_var_site(host_name, owner))
      # Text that embeds hostile text, as opposed to an author's own string
      # that happens to equal it (unsafe_for? has just cleared that one).
      !UnsafeValues.unsafe_text?(raw) && UnsafeValues.contains_unsafe?(raw)
    end

    def call_lookup_result(name : String, source : String, terms : Array(JSON::Any),
                           variables : Hash(String, JSON::Any), kwargs : Hash(String, JSON::Any)) : LookupOutcome
      result = begin
        run_wrapper({
          "path"             => source,
          "name"             => name,
          "terms"            => terms,
          "variables"        => variables,
          "kwargs"           => kwargs,
          "collection_paths" => collection_python_paths.map { |entry| JSON::Any.new(entry) },
          "trusted"          => trusted_variable_paths(variables),
        })
      rescue ex : SpawnError
        # The wrapper never RAN - carry the spawn text into the error
        # instead of only "is python3 available?".
        raise LookupUnavailableError.new(UNAVAILABLE_KIND,
          "lookup plugin wrapper failed to spawn: #{ex.message}")
      end
      # A nil wrapper response means the wrapper itself never got to
      # speak (no python3, a crash outside its own top-level handler,
      # unparseable output) - the mechanism is unavailable, not the
      # plugin broken, so it is the same degradation as an unimportable
      # `ansible` package, never a hard task failure.
      raise LookupUnavailableError.new(UNAVAILABLE_KIND,
        "lookup plugin wrapper produced no result (is python3 available?)") unless result
      unless result["ok"]?.try(&.as_bool?)
        kind = result["kind"]?.try(&.as_s?) || "error"
        detail = result["error"]?.try(&.as_s?) || "unknown error"
        # Ansible words an import failure while loading the plugin file
        # as "failed to load", without the exception class name. A plugin
        # that raises during run() is "The lookup plugin '<name>'
        # failed: <cause>" - the cause's own message with no class name,
        # and no colon at all when the cause carries no message
        # (live-verified vs 2.21.6).
        message = case kind
                  when "load"    then load_failure_message(name, detail)
                  when "missing" then "The lookup plugin '#{name}' was not found."
                  else                "The lookup plugin '#{name}' failed#{detail.empty? ? "." : ": #{detail}"}"
                  end
        raise LookupUnavailableError.new(kind, message,
          chained: result["chained"]?.try(&.as_bool?) == true)
      end
      LookupOutcome.new(
        value: result["result"]? || JSON::Any.new(nil),
        sequence: result["sequence"]?.try(&.as_bool?) != false,
        type_repr: result["type"]?.try(&.as_s?) || "<class 'NoneType'>"
      )
    end

    private def load_failure_message(name : String, detail : String) : String
      "The lookup plugin '#{name}' failed to load#{detail.empty? ? "." : ": #{detail}"}"
    end

    # The plugin's own LOAD failure for *source* - for a caller to raise -
    # or nil when it loads cleanly. Ansible's lookup() asks its plugin
    # loader for the plugin - find, IMPORT and construction - before it
    # templates the lookup terms, so a plugin that cannot load is
    # reported ahead of an undefined term beside it:
    # maxrainer.firewall_generic's `lookup('rules', fw_rules_file)` has
    # `fw_rules_file` undefined, but its `rules` plugin imports pandas, and
    # ansible-core reports only "The lookup plugin 'rules' failed to load:
    # No module named 'pandas'" (issue #2496). Only the load half runs here
    # - a plugin's run() must never see placeholder terms from a caller
    # that could not resolve them.
    #
    # nil for every outcome that is not a load failure: an unavailable
    # mechanism (no python3, no importable ansible), a LookupModule that is
    # no LookupBase (which degrades like any other unavailable plugin), or
    # a plugin that loads fine - the caller's own term handling decides
    # those, exactly as before.
    def load_error(name : String, source : String) : LookupUnavailableError?
      # The wrapper cannot load this one on a controller without ansible.
      if message = hashi_vault_load_failure(name)
        return LookupUnavailableError.new("load", message, chained: true)
      end
      result = begin
        run_wrapper({
          "path"             => source,
          "name"             => name,
          "load_only"        => true,
          "collection_paths" => collection_python_paths.map { |entry| JSON::Any.new(entry) },
        })
      rescue SpawnError
        return nil
      end
      return nil unless result
      return nil if result["ok"]?.try(&.as_bool?)
      case result["kind"]?.try(&.as_s?)
      when "load"
        LookupUnavailableError.new("load",
          load_failure_message(name, result["error"]?.try(&.as_s?) || "unknown error"),
          chained: result["chained"]?.try(&.as_bool?) == true)
      when "missing"
        LookupUnavailableError.new("missing", "The lookup plugin '#{name}' was not found.")
      end
    end

    # Distinguishes "the mechanism is not available on this controller"
    # (kind: unavailable - the caller must keep the unchanged unknown-
    # lookup fallback) from a dispatched plugin failure (any other kind
    # - the caller surfaces the real error). Callers check `unavailable?`
    # rather than matching the kind string themselves.
    class LookupUnavailableError < LookupError
      getter kind : String

      # Whether the plugin's load failure carried a wrapped cause of its
      # own (raised from inside an `except` block, or with `raise ... from`),
      # which ansible's Display walks as one more Origin-less stanza. A
      # plugin file whose module-level import of a missing package fails
      # raises the bare ImportError, with no chain - that one stays inline
      # on the params stanza (live-verified vs 2.21.6, issue #2496 vs
      # hashi_vault's wrapped hvac import).
      getter? chained : Bool

      def initialize(@kind : String, message : String, @chained : Bool = false)
        super(message)
        LookupLoadFailure.keep_inline(message) if kind == "load" && !chained
      end

      # Whether no dispatch happened at all (the mechanism is absent on
      # this controller, or the file's LookupModule is no LookupBase) - the
      # caller keeps its previous unknown-lookup behavior. False for
      # kind "error": the plugin RAN and raised, which is a real lookup
      # failure to surface, never an unknown-lookup condition.
      def unavailable? : Bool
        kind == UNAVAILABLE_KIND || kind == "not_found"
      end

      # Whether ansible's plugin loader is what fails here. That happens
      # before errors= applies, so no errors= value may rescue it.
      def load_time? : Bool
        kind == "load" || kind == "missing"
      end
    end

    # Runs the wrapper script below against one request. Returns the
    # parsed response JSON, nil when the wrapper RAN but did not answer
    # (nonzero exit, unparseable output, a post-spawn I/O failure), and
    # raises Krikri::SpawnError only when python3 could not be spawned
    # at all - LocalExecutor's #704 rule, so a wrapper that ran is never
    # reclassified as a spawn failure.
    private def run_wrapper(payload) : JSON::Any?
      # wire_json: a bigint marker must reach the lookup as a
      # real Python int, the way Ansible passes its own int objects.
      # ControllerPython retries an interpreter that answered "ansible is
      # not importable" under the one ansible-playbook itself runs under
      # (issue #778: the plain python3 on PATH need not have ansible).
      captured = ControllerPython.run_wrapper(python_executable, WRAPPER,
        Krikri.wire_json(payload.to_json))
      return nil unless captured
      return nil unless captured[:status].success?

      # The wrapper always answers with one JSON line on the LAST line of
      # stdout; a plugin that prints its own noise first (community.mongodb's
      # lookup prints its exception before re-raising, issue #3554) must not
      # corrupt the protocol. BigJson, not JSON.parse: a lookup result with
      # an integer wider than Int64 made plain JSON.parse raise
      # "Invalid Int64".
      last_line = captured[:stdout].lines.reject(&.blank?).last?
      return nil unless last_line
      parsed = (Krikri::BigJson.parse(last_line) rescue nil)
      return nil unless parsed && parsed.as_h?
      # The load's controller-context deprecations (see
      # ControllerPython#stderr_deprecations) are on stderr only, so print
      # them here - real shows them at the load, before the result.
      ControllerPython.stderr_deprecations(captured).each do |text|
        ResultDisplay.emit_core_deprecation(text)
      end
      parsed
    end

    # The controller-side wrapper: imports the plugin file, finds its
    # `LookupModule` class (required to subclass the real
    # `ansible.plugins.lookup.LookupBase`, exactly like Ansible's
    # own loader check), instantiates it with the loader/name Ansible's
    # own loader would give it, and calls `run(terms, variables=...,
    # **kwargs)`, printing the JSON-encoded result. Always responds with
    # a single-line JSON object ({"ok": true, ...} / {"ok": false, kind,
    # error}), so a plugin that prints its own noise cannot corrupt the
    # protocol - only the LAST line of stdout is parsed.
    #
    # A controller without ansible-core installed is the NORMAL krikri
    # deployment (krikri does not need it) while real ansible-playbook
    # always has it, so refusing to load a plugin there returns null
    # from krikri where real returns the plugin's value (kpg's rpm_key
    # rows, issue #1509). The wrapper therefore installs a stand-in for
    # the ansible pieces a lookup plugin imports (LookupBase/
    # AnsiblePlugin, ansible.errors, Display) when - and only when -
    # the `ansible` package itself is missing: the same approach
    # PythonModuleRunner already takes for module_utils on a bare
    # target. A plugin needing MORE of ansible's controller surface
    # than the stand-in covers still answers kind "unavailable" and
    # degrades exactly as before, so only the plugins that now run
    # change behavior.
    #
    # Two pieces of Ansible's loader are reproduced here because real
    # plugins depend on them: the plugin's DOCUMENTATION options get
    # registered with ansible's config manager and its `_load_name` set
    # (PluginLoader._load_config_defs + the loader's own name), without
    # which `self.set_options()`/`self.get_option()` raises KeyError -
    # a very common plugin idiom; and the constructor receives a real
    # DataLoader, so `self._loader.path_dwim_relative(...)` (what
    # `find_file_in_search_path` is built on) works instead of dying on
    # `None`, plus a Templar over the play variables (lazily built when
    # `ansible.template` is not already imported, so a plugin that never
    # touches it pays nothing); only the author's own strings are tagged
    # as templates for it, see #trusted_variable_paths. Both are best-effort: any
    # failure leaves the plugin instantiated with None in that slot.
    WRAPPER = <<-'PYTHON'
      import importlib.util
      import json
      import os
      import sys

      from collections.abc import Sequence


      def _missing_ansible_piece(exc):
          # ImportError/ModuleNotFoundError for an `ansible.*` module (both
          # set `name`): the plugin needs more of the real package than the
          # stand-in below provides.
          name = getattr(exc, "name", None)
          return bool(name) and name.split(".")[0] == "ansible"


      def _load_failure(exc):
          # ansible's Display merges an explicit cause (`raise ... from`, or
          # AnsibleError's orig_exc) into the message, and shows the message
          # as a stanza of its own only when the exception was merely raised
          # while handling another one - community.hashi_vault's wrapped
          # "Failed to import the required Python library (hvac)" is the
          # latter, a module-level `import pandas` has no chain at all.
          parts, seen = [], set()
          current = last = exc
          while current is not None and id(current) not in seen:
              seen.add(id(current))
              parts.append(str(current).strip())
              last = current
              current = current.__cause__ or getattr(current, "orig_exc", None)
          message = parts.pop()
          for part in reversed(parts):
              if part.endswith(message):
                  message = part
              else:
                  message = "%s: %s" % (part.rstrip(". "), message)
          chained = last.__context__ is not None and not last.__suppress_context__
          return {"ok": False, "kind": "load", "error": message, "chained": chained}


      def _add_collection_path(path):
          # A collection plugin imports its own
          # ansible_collections.<ns>.<coll>.plugins.module_utils modules;
          # real's controller has the collection root on sys.path, while
          # this wrapper only receives the plugin file's path.
          directory = os.path.dirname(os.path.abspath(path))
          while directory and os.path.basename(directory) != "ansible_collections":
              parent = os.path.dirname(directory)
              if parent == directory:
                  break
              directory = parent
          if os.path.basename(directory) == "ansible_collections":
              root = os.path.dirname(directory)
              if root and root not in sys.path:
                  sys.path.insert(0, root)


      def _prepare_collection_paths(payload):
          # The payload lists the collection roots in real's search order
          # (configured COLLECTIONS_PATHS, then sys.path - user site-packages
          # before the distro trees). Inserting each at sys.path[0] in that
          # order would leave the LAST root first, so walk it backwards: the
          # module_utils imports the loaded plugin file makes must resolve
          # from the same release real resolves the plugin file from, not
          # from an older distro copy shadowed by a user-site install
          # (issue #3548).
          for root in reversed(payload.get("collection_paths") or []):
              if root and root not in sys.path:
                  sys.path.insert(0, root)
          path = payload.get("path")
          if path:
              _add_collection_path(path)


      def _install_ansible_shim():
          import types

          class AnsibleError(Exception):
              def __init__(self, message="", orig_exc=None):
                  super(AnsibleError, self).__init__(message)
                  self.message = message
                  self.orig_exc = orig_exc

              def __str__(self):
                  return self.message

          class AnsibleLookupError(AnsibleError):
              pass

          class AnsibleFileNotFound(AnsibleError):
              pass

          class AnsibleOptionsError(AnsibleError):
              pass

          class AnsibleParserError(AnsibleError):
              pass

          class AnsibleUndefinedVariable(AnsibleError):
              pass

          class AnsibleConnectionFailure(AnsibleError):
              pass

          class AnsibleAuthenticationFailure(AnsibleConnectionFailure):
              pass

          class AnsibleActionFail(AnsibleError):
              pass

          class AnsibleActionSkip(AnsibleError):
              pass

          class Display(object):
              # Everything goes to stderr: stdout carries this wrapper's
              # JSON response, so a plugin's console line would corrupt it.
              def display(self, msg, color=None, stderr=False, screen_only=False,
                          log_only=False, newline=True):
                  sys.stderr.write("%s\n" % msg if newline else "%s" % msg)

              def verbose(self, msg, host=None, caplevel=2):
                  # Settled level unknown on this side, and printing a -vvv
                  # line on a default-verbosity run (or vice versa) would
                  # itself be a divergence: stay quiet like real without -v.
                  pass

              def v(self, msg, host=None):
                  pass

              def vv(self, msg, host=None):
                  pass

              def vvv(self, msg, host=None):
                  pass

              def vvvv(self, msg, host=None):
                  pass

              def debug(self, msg, host=None):
                  pass

              def warning(self, msg, formatted=False):
                  sys.stderr.write("[WARNING]: %s\n" % msg)

              def error(self, msg, wrap_text=True):
                  sys.stderr.write("[ERROR]: %s\n" % msg)

              def deprecated(self, msg, version=None, removed=False):
                  if removed:
                      sys.stderr.write("[ERROR]: %s. This feature was removed%s.\n"
                                       % (msg, " in " + version if version else ""))
                  else:
                      sys.stderr.write("[DEPRECATION WARNING]: %s. This feature will be removed%s.\n"
                                       % (msg, " in a release after " + version if version else ""))

              def banner(self, msg, color=None):
                  sys.stderr.write("%s\n" % msg)

          display = Display()

          class AnsiblePlugin(object):
              allow_extras = False
              _load_name = ""

              def __init__(self):
                  self._options = {}

              @property
              def plugin_type(self):
                  return self.__class__.__name__.lower().replace("module", "")

              # Real get_option falls back to the DOCUMENTATION-defined
              # default; reading that needs PyYAML, which a host without
              # ansible need not have, so only set_options()/set_option()
              # values resolve here and an unconfigured option raises
              # KeyError exactly like real's own missing-option path.
              def get_option(self, option, hostvars=None):
                  return self._options[option]

              def get_options(self, hostvars=None):
                  return dict(self._options)

              def set_option(self, option, value):
                  self._options[option] = value

              def set_options(self, task_keys=None, var_options=None, direct=None):
                  if direct:
                      self._options.update(direct)

              def matches_name(self, possible_names):
                  return False

          class LookupBase(AnsiblePlugin):
              accept_args_markers = False
              accept_lazy_markers = False

              def __init__(self, loader=None, templar=None, **kwargs):
                  super(LookupBase, self).__init__()
                  self._loader = loader
                  self._templar = templar
                  self._display = display

              def get_basedir(self, variables):
                  if "role_path" in variables:
                      return variables["role_path"]
                  if self._loader is not None:
                      return self._loader.get_basedir()
                  return variables.get("playbook_dir") or os.getcwd()

              @staticmethod
              def _flatten(terms):
                  ret = []
                  for term in terms:
                      if isinstance(term, (list, tuple)):
                          ret.extend(term)
                      else:
                          ret.append(term)
                  return ret

              @staticmethod
              def _combine(a, b):
                  results = []
                  for x in a:
                      for y in b:
                          results.append(LookupBase._flatten([x, y]))
                  return results

              @staticmethod
              def _flatten_hash_to_list(terms):
                  ret = []
                  for key in terms:
                      ret.append({"key": key, "value": terms[key]})
                  return ret

              def run(self, terms, variables, **kwargs):
                  raise NotImplementedError

              def find_file_in_search_path(self, myvars, subdir, needle, ignore_missing=False):
                  if "ansible_search_path" in myvars:
                      paths = myvars["ansible_search_path"]
                  else:
                      paths = [self.get_basedir(myvars)]
                  if self._loader is not None:
                      return self._loader.path_dwim_relative_stack(
                          paths, subdir, needle, is_role=bool("role_path" in myvars))
                  for path in paths:
                      candidate = os.path.join(path, subdir, needle)
                      if os.path.exists(candidate):
                          return candidate
                  return None

              def _deprecate_inline_kv(self):
                  pass

          def _module(name, package=False):
              module = types.ModuleType(name)
              if package:
                  module.__path__ = []
              sys.modules[name] = module
              return module

          ansible = _module("ansible", package=True)
          errors = _module("ansible.errors")
          plugins = _module("ansible.plugins", package=True)
          lookup = _module("ansible.plugins.lookup", package=True)
          utils = _module("ansible.utils", package=True)
          display_module = _module("ansible.utils.display")

          errors.AnsibleError = AnsibleError
          errors.AnsibleLookupError = AnsibleLookupError
          errors.AnsibleFileNotFound = AnsibleFileNotFound
          errors.AnsibleOptionsError = AnsibleOptionsError
          errors.AnsibleParserError = AnsibleParserError
          errors.AnsibleUndefinedVariable = AnsibleUndefinedVariable
          errors.AnsibleConnectionFailure = AnsibleConnectionFailure
          errors.AnsibleAuthenticationFailure = AnsibleAuthenticationFailure
          errors.AnsibleActionFail = AnsibleActionFail
          errors.AnsibleActionSkip = AnsibleActionSkip
          plugins.AnsiblePlugin = AnsiblePlugin
          plugins.get_plugin_class = lambda obj: (
              obj.lower().replace("module", "") if isinstance(obj, str)
              else obj.__class__.__name__.lower().replace("module", ""))
          lookup.LookupBase = LookupBase
          lookup.__all__ = ["LookupBase"]
          display_module.Display = Display
          display_module.display = display

          ansible.errors = errors
          ansible.plugins = plugins
          ansible.utils = utils
          plugins.lookup = lookup
          utils.display = display_module

          return LookupBase


      _unavailable = None
      _shimmed = False
      try:
          from ansible.plugins.lookup import LookupBase
      except ModuleNotFoundError as exc:
          # Only a MISSING ansible package gets the stand-in; an installed
          # one whose lookup module fails to import keeps the old
          # unavailable verdict - something else is wrong there.
          if _missing_ansible_piece(exc):
              LookupBase = _install_ansible_shim()
              _shimmed = True
          else:
              _unavailable = "%s: %s" % (type(exc).__name__, exc)
      except Exception as exc:
          _unavailable = "%s: %s" % (type(exc).__name__, exc)


      def _load_plugin(path):
          modname = "krikri_lookup_%d" % hash(path)
          spec = importlib.util.spec_from_file_location(modname, path)
          if spec is None or spec.loader is None:
              raise ImportError("cannot load lookup plugin: %s" % path)
          module = importlib.util.module_from_spec(spec)
          spec.loader.exec_module(module)
          return module


      def _register_config(module, name):
          doc = getattr(module, "DOCUMENTATION", None)
          if not doc:
              return
          try:
              import yaml
              from ansible import constants as C
              from ansible.parsing.yaml.loader import AnsibleLoader
              parsed = yaml.load(doc, Loader=AnsibleLoader)
              if isinstance(parsed, dict) and isinstance(parsed.get("options"), dict):
                  C.config.initialize_plugin_configuration_definitions(
                      "lookup", name, parsed["options"])
          except Exception:
              pass


      def _module_name(path):
          # The name ansible imports the file under, which its own error
          # for a file without a LookupModule spells out.
          parts = os.path.splitext(os.path.abspath(path))[0].split(os.sep)
          if "ansible_collections" in parts:
              return ".".join(parts[parts.index("ansible_collections"):])
          return "ansible.plugins.lookup." + parts[-1]


      def _tag_trusted_data(value, trusted):
          # Ansible tags the strings it read from a playbook, role or vars
          # file with TrustedAsTemplate, and its Templar returns any other
          # string unrendered. JSON drops the tags, so krikri lists the
          # paths of the strings that had one; nothing else is tagged.
          if _shimmed or not trusted:
              return value
          try:
              from ansible._internal._datatag._tags import TrustedAsTemplate
              tag = TrustedAsTemplate().tag
          except Exception:
              return value
          for path in trusted:
              container = value
              for step in path[:-1]:
                  container = container[step]
              container[path[-1]] = tag(container[path[-1]])
          return value


      class _LazyTemplar(object):
          # Ansible hands a lookup a real Templar over the play variables.
          # Build it on first use: importing ansible.template adds ~60ms to
          # every wrapper process, which would tax plugins that never touch
          # it.
          def __init__(self, loader, variables):
              object.__setattr__(self, "_krikri_loader", loader)
              object.__setattr__(self, "_krikri_variables", variables)
              object.__setattr__(self, "_krikri_real", None)

          def _krikri_templar(self):
              real = object.__getattribute__(self, "_krikri_real")
              if real is None:
                  from ansible.template import Templar
                  real = Templar(
                      loader=object.__getattribute__(self, "_krikri_loader"),
                      variables=object.__getattribute__(self, "_krikri_variables"))
                  object.__setattr__(self, "_krikri_real", real)
              return real

          def __getattr__(self, name):
              try:
                  real = self._krikri_templar()
              except Exception:
                  raise AttributeError(
                      "'NoneType' object has no attribute '%s'" % name)
              return getattr(real, name)

          def __setattr__(self, name, value):
              setattr(self._krikri_templar(), name, value)

          def __bool__(self):
              try:
                  self._krikri_templar()
              except Exception:
                  return False
              return True

          def __repr__(self):
              try:
                  return repr(self._krikri_templar())
              except Exception:
                  return "None"


      def _make_templar(loader, variables):
          if _shimmed:
              return None
          try:
              if "ansible.template" in sys.modules:
                  from ansible.template import Templar
                  return Templar(loader=loader, variables=variables)
              return _LazyTemplar(loader, variables)
          except Exception:
              return None


      def _instantiate(module, plugin_class, name, variables):
          _register_config(module, name)
          loader = None
          try:
              from ansible.parsing.dataloader import DataLoader
              loader = DataLoader()
          except Exception:
              pass
          templar = _make_templar(loader, variables)
          # Like ansible's loader: _load_name is set before the constructor,
          # which runs exactly once and may itself use it.
          instance = object.__new__(plugin_class)
          instance._load_name = name
          instance.__init__(loader=loader, templar=templar)
          return instance


      def _serialize(value):
          if isinstance(value, (set, frozenset)):
              return list(value)
          if isinstance(value, bytes):
              return value.decode("utf-8", "replace")
          return str(value)


      def _is_sequence(value):
          if isinstance(value, (str, bytes)):
              return False
          return isinstance(value, Sequence)


      def main():
          payload = json.loads(sys.stdin.read())
          if _unavailable is not None:
              sys.stdout.write(json.dumps(
                  {"ok": False, "kind": "unavailable",
                   "error": "ansible is not importable by the controller python3: %s"
                            % _unavailable}))
              return
          try:
              _prepare_collection_paths(payload)
              path = payload.get("path")
              module = _load_plugin(path)
              if not hasattr(module, "LookupModule"):
                  raise AttributeError("module '%s' has no attribute 'LookupModule'"
                                       % _module_name(path))
              plugin_class = module.LookupModule
              if not isinstance(plugin_class, type) or \
                      not issubclass(plugin_class, LookupBase):
                  sys.stdout.write(json.dumps(
                      {"ok": False, "kind": "not_found",
                       "error": "no LookupModule subclass of LookupBase in %s" % path}))
                  return
              variables = _tag_trusted_data(payload.get("variables") or {}, payload.get("trusted"))
              # Construction belongs to the load: ansible's loader does both
              # before errors= or the lookup terms come into play.
              instance = _instantiate(module, plugin_class,
                                      os.path.basename(path).rsplit(".", 1)[0],
                                      variables)
          except Exception as exc:
              # A plugin importing more of ansible than the stand-in
              # provides cannot run on this controller: degrade exactly as
              # before instead of turning it into a hard load failure.
              if _shimmed and isinstance(exc, ImportError) and _missing_ansible_piece(exc):
                  sys.stdout.write(json.dumps(
                      {"ok": False, "kind": "unavailable",
                       "error": "ansible is not importable by the controller python3 "
                                "and the built-in stand-in does not cover this plugin: %s"
                                % exc}))
              # ansible's loader treats an incomplete (abstract) plugin as absent.
              elif isinstance(exc, TypeError) and exc.args and "abstract" in str(exc.args[0]):
                  sys.stdout.write(json.dumps(
                      {"ok": False, "kind": "missing", "error": str(exc)}))
              else:
                  sys.stdout.write(json.dumps(_load_failure(exc)))
              return
          if payload.get("load_only"):
              # The caller only asks whether ansible's loader could produce
              # the plugin (it runs before the lookup terms are templated).
              sys.stdout.write(json.dumps({"ok": True, "result": None,
                                           "sequence": True,
                                           "type": "<class 'NoneType'>"}))
              return
          result = instance.run(payload.get("terms") or [], variables=variables,
                                **(payload.get("kwargs") or {}))
          sys.stdout.write(json.dumps({"ok": True, "result": result,
                                       "sequence": _is_sequence(result),
                                       "type": str(type(result))},
                                      default=_serialize))


      try:
          main()
      # BaseException, not Exception: a plugin's `sys.exit()` raises
      # SystemExit, which would otherwise kill the wrapper before any
      # JSON response - reported as a kind "error" plugin failure here
      # rather than silently degrading the whole mechanism.
      except BaseException as exc:
          # Ansible reports only the exception's own message as the
          # lookup failure's cause, never the exception class name.
          # A `raise ... from` cause is part of ansible's message.
          failure = _load_failure(exc)
          failure["kind"] = "error"
          sys.stdout.write(json.dumps(failure))
      PYTHON
  end
end
