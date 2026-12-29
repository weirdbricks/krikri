require "../playbook_parser"

module Krikri
  class PlaybookParser
    # The Python class name Ansible's mod_args refuses for a non-string,
    # non-mapping free-form meta value (nil for acceptable shapes).
    # Bools ride untagged ("<class 'bool'>"); the other scalars/containers
    # carry 2.19's datatag subclasses.
    # Ansible's datatag package prefix - every _AnsibleTagged* class name
    # below is spelled with it (issue #3285 dedup of 5 drifting tables).
    DATATAG_PREFIX = "ansible.module_utils._internal._datatag."

    # Base._validate_attributes' suppression hint, spelled identically
    # at every invalid-attribute refusal (issue #3285).
    INVALID_ATTRIBUTE_SUPPRESSION = "This error can be suppressed as a warning using the \"invalid_task_attribute_failed\" configuration"

    private def self.invalid_attribute_message(key : String, kind : String) : String
      "'#{key}' is not a valid attribute for a #{kind}\n#{INVALID_ATTRIBUTE_SUPPRESSION}"
    end

    # The one datatag class-name table (issue #3285): Ansible's Python
    # type() spelling for a YAML value - tagged subclasses for str/int/
    # float/list/dict/date, plain "bool"/"NoneType" for the untagged
    # scalars.
    private def self.datatag_type_name(raw : Nil | Bool | Int64 | Float64 | String | Time | Array(YAML::Any) | Hash(YAML::Any, YAML::Any) | Set(YAML::Any) | Slice(UInt8)) : String
      case raw
      when String           then "#{DATATAG_PREFIX}_AnsibleTaggedStr"
      when Int64            then "#{DATATAG_PREFIX}_AnsibleTaggedInt"
      when Float64          then "#{DATATAG_PREFIX}_AnsibleTaggedFloat"
      when Bool             then "bool"
      when Array(YAML::Any) then "#{DATATAG_PREFIX}_AnsibleTaggedList"
      when Time             then "#{DATATAG_PREFIX}_AnsibleTaggedDate"
      when nil              then "NoneType"
      else                       "#{DATATAG_PREFIX}_AnsibleTaggedDict"
      end
    end

    private def self.unexpected_parameter_message(type_name : String) : String
      "unexpected parameter type in action: <class '#{type_name}'>"
    end

    private def self.unexpected_meta_param_type(meta_yaml : YAML::Any) : String?
      case meta_yaml.raw
      when Int64, Float64, Bool, Array(YAML::Any)
        datatag_type_name(meta_yaml.raw)
      end
    end

    # Python class name of a YAML value as Ansible 2.19's datatag types
    # render it in "Expected a string/dict for X but got <class ...>
    # instead" messages (live-verified vs 2.19.11: strings, ints, floats
    # and lists ride the tagged subclasses, bools are plain, and an
    # explicit YAML null is NoneType).
    private def self.include_arg_type_name(yaml : YAML::Any) : String
      datatag_type_name(yaml.raw)
    end

    # The include directive's name exactly as written in the task
    # ("include_role", "ansible.builtin.import_tasks", ...) -
    # Ansible's validation messages use task.action, which is the
    # as-written spelling, not a canonical FQCN (live-verified vs
    # 2.19.11: a short-form `include_role: {}` errors as "... for
    # include_role.").
    private def self.written_directive_key(task_hash : Hash(YAML::Any, YAML::Any), name : String) : String
      task_hash.keys.each do |key|
        key_str = key.to_s
        return key_str if key_str == name || key_str == "ansible.builtin.#{name}" || key_str == "ansible.legacy.#{name}"
      end
      name
    end

    # Python truthiness of an include directive argument value - Ansible's
    # check_options branches on `if not task.args.get(...)` and
    # `if apply_attrs and ...`, so an empty string, null, false, 0 and an
    # empty mapping are all falsy there.
    private def self.include_arg_truthy?(yaml : YAML::Any?) : Bool
      return false unless yaml
      case raw = yaml.raw
      when nil                        then false
      when Bool                       then raw
      when Int64                      then raw != 0
      when Float64                    then raw != 0.0
      when String                     then !raw.empty?
      when Hash(YAML::Any, YAML::Any) then !raw.empty?
      when Array(YAML::Any)           then !raw.empty?
      else                                 true
      end
    end

    # include_vars file:/dir: kind as {path, type_error}: non-empty string = path;
    # falsy = {nil,nil}; truthy non-string crashes with its Python type name
    # (live-verified vs 2.21.6: tagged int/float/list/dict, bools plain).
    private def self.include_vars_path_kind(yaml : YAML::Any) : {String?, String?}
      case raw = yaml.raw
      when String
        raw.empty? ? {nil, nil} : {raw, nil}
      else
        return {nil, nil} unless include_arg_truthy?(yaml)
        type_name = datatag_type_name(raw).split('.').last
        {nil, type_name}
      end
    end

    # Ansible's Task.preprocess_data loop rewrite runs BEFORE any
    # attribute validation or directive load - a second loop source
    # (a literal `loop:` plus any `with_<lookup>:`) refuses with
    # "duplicate loop in task: <lookup>", and a valueless `with_*`
    # with "you must specify a value when using <key>" - both rc=1
    # with the task's own Origin (live-verified vs 2.21.6). A literal
    # `loop: null` does not count (real's check is `is not None`), and
    # the FIRST offending with_ key in playbook order is the one named
    # (the ds walk is ordered). Blocks never reach this (Block has no
    # such preprocess - its loop keys are plain invalid attributes).

    # True when the raw task hash carries a loop source real's
    # preprocess would produce (non-null `loop:` or any known
    # `with_<lookup>:` key, valueless or not - the dup/null refusals
    # already fired by the time this runs).
    private def self.task_hash_has_loop?(task_hash : Hash(YAML::Any, YAML::Any)) : Bool
      (v = task_hash["loop"]?) && !v.raw.nil? ? true : task_hash.any? { |key, _| loop_keyword_name?(key) }
    end

    # Real's preprocess rewrites a `with_<name>:` key only when <name> is
    # a lookup its loader can resolve (Task.preprocess_data's
    # `k.removeprefix("with_") in lookup_loader`); every other
    # with_-prefixed key is not a loop keyword at all.
    private def self.loop_keyword_name?(key : YAML::Any) : Bool
      name = key.as_s?
      !name.nil? && name.starts_with?("with_") && registered_loop_lookup?(name)
    end

    private def self.raise_loop_preprocess_error(task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, task_prefix : String) : Nil
      loop_present = (v = task_hash["loop"]?) && !v.raw.nil?
      task_hash.each do |key, value|
        key_str = key.to_s
        raise_loop_lookup_tombstone(key_str) if key_str.starts_with?("with_")
        next unless loop_keyword_name?(key)
        if loop_present
          render = origin_error_render_at("duplicate loop in task: #{key_str.sub(/^with_/, "")}", source_file, source_map, source_map.try(&.at?(task_prefix)))
          raise LoopPreprocessError.new(render)
        end
        if value.raw.nil?
          render = origin_error_render_at("you must specify a value when using #{key_str}", source_file, source_map, source_map.try(&.at?(task_prefix)))
          raise LoopPreprocessError.new(render)
        end
        loop_present = true
      end
    end

    # Real's helpers.py refusal for a looped STATIC import.
    private def self.raise_static_import_loop_error(action_word : String, source_file : String?, source_map : YamlSourceMap?, task_prefix : String) : Nil
      render = origin_error_render_at("You cannot use loops on '#{action_word}' statements. You should use 'include_#{action_word.sub(/^import_/, "")}' instead.", source_file, source_map, source_map.try(&.at?(task_prefix)))
      raise IncludeDirectiveError.new(render)
    end

    private def self.raise_include_directive_error(message : String, with_origin : Bool, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Nil
      render = if with_origin
                 origin_error_render(message, source_file, source_map, task_source_prefix(source_prefix, source_index))
               else
                 # The FROM_ARGS raise carries no obj=data, so real renders
                 # just the [ERROR] line - no Origin block, no trailing
                 # blank (live-verified vs 2.19.11).
                 "[ERROR]: #{message}\n"
               end
      raise IncludeDirectiveError.new(render)
    end

    # The stderr block Ansible prints when an import_role:'s boolean keyword
    # cannot be converted to a bool at playbook-load time: the same
    # rendering as any other error block (collapsed brief, then the two
    # non-collapsible cause links - "Error processing keyword 'x'." and
    # the conversion error - each with the VALUE's own Origin block),
    # minus the task-level "Task failed." link Ansible's dynamic include_role:
    # form has, because no task ever ran. Built here because the source
    # map lives here.
    private def self.role_bool_keyword_render(failure : RoleBoolKeywords::Failure, source_file : String?) : String
      origin = if pos = failure.origin
                 source_file.try { |path| ErrorBlock.origin_context(path, pos[0], pos[1]) }
               end
      keyword = ErrorBlock.keyword_chain(failure.keyword, failure.conversion_message, origin, origin)
      "[ERROR]: " + ErrorBlock.format_event(keyword)
    end

    # Stderr block for an undefined var in a static import path (live-verified vs
    # 2.19.11): two-segment cause chain, inner Origin at the path VALUE (file: in
    # mapping form). Nil without a source position (renders bare).
    private def self.static_import_undefined_render(import_path : String, cause : String, source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32, directive_key : String = "import_tasks", value_key : String? = nil) : String?
      return nil unless source_file && source_map
      prefix = task_source_prefix(source_prefix, source_index)
      task_pos = source_map.at?(prefix)
      value_pos = source_map.at?(value_key ? "#{prefix}/#{directive_key}/#{value_key}" : "#{prefix}/#{directive_key}")
      # A mapping form without the expected argument node in the map (a
      # non-scalar file value) falls back to the directive's own position
      # rather than dropping the block.
      value_pos ||= source_map.at?("#{prefix}/#{directive_key}")
      return nil unless task_pos && value_pos
      path = File.expand_path(source_file)
      cause_node = ErrorBlock::Node.new(cause, source_context: ErrorBlock.origin_context(path, value_pos[0], value_pos[1]))
      node = ErrorBlock::Node.new(
        "Error when evaluating variable in import path '#{import_path}'.",
        source_context: ErrorBlock.origin_context(path, task_pos[0], task_pos[1]),
        help_text: "When using static imports, ensure that any variables used in their names are defined in vars/vars_files\n" \
                   "or extra-vars passed in from the command line. Static imports cannot use variables from facts or inventory\n" \
                   "sources like group or host vars.")
      node.with_chain(ErrorBlock::DIRECT_CAUSE, true, cause_node)
      "[ERROR]: " + ErrorBlock.format_event(node)
    end

    # The `with_<lookup>:` key an import statement carries, if any. See
    # try_parse_import_tasks's attribute/loop checks.
    private def self.import_with_keyword(hash : Hash(YAML::Any, YAML::Any)) : {String, YAML::Any}?
      hash.each do |key, value|
        next unless name = key.as_s?
        return {name, value} if name.starts_with?("with_")
      end
      nil
    end

    # The first `with_<name>:` key naming a lookup real cannot resolve, in
    # playbook key order - the order Base._validate_attributes walks.
    private def self.first_unregistered_loop_keyword(hash : Hash(YAML::Any, YAML::Any)) : String?
      hash.each_key do |key|
        name = key.as_s?
        next unless name && name.starts_with?("with_")
        raise_loop_lookup_tombstone(name)
        return name unless registered_loop_lookup?(name)
      end
      nil
    end

    # A with_<lookup> whose lookup plugin a captured collection
    # tombstoned raises at load time with the tombstone's removal message,
    # the same refusal real's lookup loader raises while preprocessing the
    # task (issue #3554).
    private def self.raise_loop_lookup_tombstone(with_keyword : String) : Nil
      return unless with_keyword.starts_with?("with_")
      leaf = with_keyword[5..]
      leaf = leaf.sub(/^ansible\.(builtin|legacy)\./, "")
      return if leaf.empty?
      if message = CollectionIndex.lookup_removal_message(leaf)
        raise RemovedLookupError.new(message)
      end
    end

    # Whether real treats a `with_<name>:` key as a loop keyword at all:
    # Task.preprocess_data rewrites it only when <name> is in its lookup
    # loader, i.e. ansible.builtin's own lookup plugins plus the builtin
    # runtime's lookup redirect table onto installed collections (bare
    # `flattened`/`filetree`/`dig`/`cartesian`). Any other name (`groups`,
    # `hostvars`, `csv`, `tar`, a typo) is left in the task data and
    # Base._validate_attributes refuses the playbook at load time (issue
    # #2800).
    private def self.registered_loop_lookup?(with_keyword : String) : Bool
      leaf = with_keyword[5..]
      return false if leaf.empty?
      # A collection-qualified lookup (with_community.general.filetree) is
      # a plugin real's loader can find; no local short-name table knows it.
      return true if leaf.includes?('.')
      # nil is undecidable (a tree-less captured redirect target the
      # capture could not settle, an empty captured file tree) and stays
      # permissive like the #3407 action-chain verdicts.
      CollectionIndex.bare_lookup_resolves?(leaf) != false
    end

    # Task._preprocess_with_loop's two load errors, reproduced in
    # declaration order: "duplicate loop in task: <lookup>" when a with_*
    # follows an already-assigned loop, and "you must specify a value when
    # using with_<lookup>" for a null one. nil when neither fires.
    private def self.static_import_loop_preprocess_error(hash : Hash(YAML::Any, YAML::Any)) : String?
      loop_seen = false
      hash.each do |key, value|
        name = key.as_s?
        next unless name
        if name == "loop"
          loop_seen = true unless value.raw.nil?
        elsif name.starts_with?("with_") && registered_loop_lookup?(name)
          lookup = name[5..]
          return "duplicate loop in task: #{lookup}" if loop_seen
          return "you must specify a value when using #{name}" if value.raw.nil?
          loop_seen = true
        end
      end
      nil
    end

    # The loop source a statement carries, or nil for no loop / a null
    # loop:/with_*: (real's Task._loop stays None there).
    private def self.import_loop_value(hash : Hash(YAML::Any, YAML::Any)) : YAML::Any?
      if loop_yaml = hash["loop"]?
        return loop_yaml unless loop_yaml.raw.nil?
      end
      if with_keyword = import_with_keyword(hash)
        return with_keyword[1] unless with_keyword[1].raw.nil?
      end
      nil
    end

    # The stderr block for a static import whose resolved target is
    # missing. ansible-core 2.21 renders the DataLoader's
    # AnsibleFileNotFound as ONE "[ERROR]:" line - the chained OSError
    # folded in with ": " (the head's trailing period dropped), then the
    # exception class's own help text appended after a space (live-
    # verified against 2.21.6). No Origin block: nothing here is a task or
    # a parser error.
    private def self.static_import_missing_file_render(resolved_path : String) : String
      node = ErrorBlock::Node.new(
        "Unable to retrieve file contents. #{NeedleLookup.not_found_message(resolved_path, [] of String)}",
        help_text: "If you are using a module and expect the file to exist on the remote, see the remote_src option.")
      node.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new("[Errno 2] No such file or directory: '#{resolved_path}'"))
      "[ERROR]: " + ErrorBlock.format_event(node)
    end

    # ansible-core's own `if not data` test on a loaded tasks document.
    # Python truthiness, not "is the document nil": an empty sequence or
    # mapping, False, 0/0.0 and "" are all falsy, so both a static import
    # (where they warn "file ... is empty and had no tasks to include")
    # and a role's own entry file (RoleLoader) skip them instead of
    # raising the non-list parser refusal.
    def self.tasks_document_falsy?(yaml : YAML::Any) : Bool
      case raw = yaml.raw
      when Nil, Bool
        !raw
      when Int64
        raw == 0
      when Float64
        raw == 0.0
      when String
        raw.empty?
      when Array(YAML::Any)
        raw.empty?
      when Hash(YAML::Any, YAML::Any)
        raw.empty?
      else
        false
      end
    end

    # The stderr block for a tasks document that is a truthy non-list -
    # a static import's target, or a role's own tasks/handlers entry file
    # (whose message names the role, see `role_tasks_not_list_message`).
    # `obj=data` makes real's parser error print the DataLoader's own
    # origin for the document: a str/mapping/date keeps its libyaml
    # line/column and excerpt, an int/float carries only the file tag,
    # and a bool (unrepresentable as a tagged Python scalar) has no
    # origin at all and falls back to the value's repr under "<unknown>"
    # - live-verified vs 2.21.6 for each shape.
    def self.tasks_document_not_list_render(message : String, resolved_path : String, yaml : YAML::Any, source_map : YamlSourceMap?) : String
      case raw = yaml.raw
      when Bool
        "[ERROR]: #{message}\n#{unknown_bool_origin(raw)}\n\n"
      when Int64, Float64
        "[ERROR]: #{message}\nOrigin: #{File.expand_path(resolved_path)}\n\n"
      else
        origin_error_render_at(message, resolved_path, source_map, source_map.try(&.at?("")))
      end
    end

    # Real's message for a role entry file that is a truthy non-list:
    # Role._load_role_data catches the assertion helpers.py's
    # load_list_of_blocks raises and wraps it in a parser error naming
    # the role, so the document's Python `str()` and `type()` spellings
    # follow the base sentence after ": ". The file label stays the
    # role's DEFAULT entry filename even when tasks_from:/handlers_from:
    # selected another file, because real hard-codes it in that message
    # (live-verified vs 2.21.6).
    def self.role_tasks_not_list_message(role_name : String, handler : Bool, yaml : YAML::Any) : String
      entry_file = handler ? "handlers/main.yml" : "tasks/main.yml"
      "The #{entry_file} file for role '#{role_name}' must contain a list of tasks: " \
      "#{tasks_document_str(yaml)} should be a list or None but is <class '#{tasks_document_python_class(yaml)}'>"
    end

    # Python's str() of a YAML scalar/document - a bare string stays
    # unquoted, a container comes out in its repr form (str(dict) IS
    # repr(dict)), and a date prints as its ISO day.
    private def self.tasks_document_str(yaml : YAML::Any) : String
      case raw = yaml.raw
      when String         then raw
      when Bool           then python_bool_text(raw)
      when Int64, Float64 then raw.to_s
      when Time           then raw.to_s("%Y-%m-%d")
      else                     RoleBoolKeywords.python_repr(yaml)
      end
    end

    # Python's type() of the same document, as the DataLoader tags it -
    # bool is Python's own and carries no _AnsibleTagged subclass.
    private def self.tasks_document_python_class(yaml : YAML::Any) : String
      # nil reaches here only via a truthy non-list document, where the
      # historical else arm named it Dict; keep that spelling for nil
      # rather than NoneType.
      return "#{DATATAG_PREFIX}_AnsibleTaggedDict" if yaml.raw.nil?
      datatag_type_name(yaml.raw)
    end

    # A malformed imported task list, as ansible reaches it: the repr and
    # Python class of the `ds` load_list_of_tasks asserts on, and the
    # source-map path of the block whose _load wraps the AssertionError
    # (nil = the top-level implicit group, which has no data tag and so
    # reports "<unknown>").
    record MalformedImportedList,
      repr : String,
      tagged : Bool,
      origin_path : String?,
      section : String = "block"

    private def self.explicit_block_entry?(yaml : YAML::Any) : Bool
      hash = yaml.as_h? || return false
      {"block", "rescue", "always"}.any? { |key| hash.has_key?(YAML::Any.new(key)) }
    end

    # Reproduces load_list_of_blocks' grouping at the imported file's TOP
    # level: consecutive non-block entries become one implicit block (whose
    # list is a fresh plain Python list, hence class 'list' and an
    # "<unknown>" origin), while an explicit block is loaded on its own -
    # its `block:`/`rescue:`/`always:` list goes straight to
    # load_list_of_tasks, so the assertion names that original tagged list
    # and Block._load points the Origin at the block mapping. nil entries
    # are skipped by the grouping but are ordinary non-dicts INSIDE an
    # explicit block's list - matching live 2.21.6 behavior.
    private def self.first_malformed_imported_list(yaml : YAML::Any) : MalformedImportedList?
      list = yaml.as_a? || return nil
      i = 0
      while i < list.size
        item = list[i]
        if item.raw.nil?
          i += 1
          next
        end
        path = i.to_s
        if explicit_block_entry?(item)
          if failure = malformed_explicit_block(item, path)
            return failure
          end
          i += 1
          next
        end
        group = [] of YAML::Any
        while i < list.size && !list[i].raw.nil? && !explicit_block_entry?(list[i])
          group << list[i]
          i += 1
        end
        if group.any? { |entry| entry.as_h?.nil? }
          return MalformedImportedList.new(RoleBoolKeywords.python_repr(YAML::Any.new(group)), false, nil)
        end
      end
      nil
    end

    private def self.malformed_explicit_block(block : YAML::Any, path : String) : MalformedImportedList?
      hash = block.as_h? || return nil
      {"block", "rescue", "always"}.each do |attr|
        list = hash[YAML::Any.new(attr)]?.try(&.as_a?) || next
        list.each_with_index do |child, index|
          if child.as_h?.nil?
            return MalformedImportedList.new(RoleBoolKeywords.python_repr(YAML::Any.new(list)), true, path, attr)
          end
          next unless explicit_block_entry?(child)
          if failure = malformed_explicit_block(child, "#{path}/#{attr}/#{index}")
            return failure
          end
        end
      end
      nil
    end

    # The stderr block for a static import list holding a non-mapping
    # entry. Real's parser error names the whole `ds` list (never the
    # offending element); the implicit-group case also reprints its repr
    # under "<unknown>", while an explicit block's assertion is labeled
    # with that block's own Origin and no extra repr - live-verified vs
    # 2.21.6.
    private def self.malformed_imported_tasks_render(resolved_path : String?, yaml : YAML::Any, source_map : YamlSourceMap?, source_prefix : String = "") : String
      failure = first_malformed_imported_list(yaml)
      return "[ERROR]: A malformed block was encountered while loading block\n" unless failure
      class_name = failure.tagged ? "#{DATATAG_PREFIX}_AnsibleTaggedList" : "list"
      message = "A malformed block was encountered while loading #{failure.section}: " \
                "The ds (#{failure.repr}) should be a dict but was a <class '#{class_name}'>"
      if origin_path = failure.origin_path
        key = source_prefix.empty? ? origin_path : "#{source_prefix}/#{origin_path}"
        origin_error_render_at(message, resolved_path, source_map, source_map.try(&.at?(key)))
      else
        "[ERROR]: #{message}\n#{unknown_origin_excerpt(failure.repr)}\n\n"
      end
    end

    # The counterfeited traceback for a non-string import_tasks: file:
    # value (StaticImportNonStringFileError), or nil when the context is
    # one whose real traceback frames this render does not cover (role
    # tasks, blocks, nested imports - they load through different
    # helpers.py frames and keep the missing-file render) or the value is
    # not one of the scalars real crashes on. Real reaches path_dwim only
    # through the mapping form's file: argument (the free-form scalar is
    # refused earlier by mod_args), so only that key triggers it.
    private def self.static_import_non_string_file_crash(import_value : YAML::Any, source_prefix : String, role_path : String?, handler : Bool) : String?
      return nil if role_path
      section = if handler && source_prefix.ends_with?("/handlers")
                  :handlers
                elsif !handler && source_prefix.ends_with?("/pre_tasks")
                  :pre_tasks
                elsif !handler && source_prefix.ends_with?("/post_tasks")
                  :post_tasks
                elsif !handler && source_prefix.ends_with?("/tasks")
                  :tasks
                else
                  return nil
                end
      file_yaml = nil
      if dict = import_value.as_h?
        file_yaml = dict["file"]? || dict["_raw_params"]?
      end
      return nil unless file_yaml
      type_name = case file_yaml.raw
                  when Int64, Float64, Bool, Array(YAML::Any), Hash(YAML::Any, YAML::Any)
                    datatag_type_name(file_yaml.raw).split('.').last
                  else
                    return nil
                  end
      static_import_non_string_file_crash_render(type_name, section)
    end

    # Stderr block for a play-level static import's non-string `file:` scalar:
    # real dies uncaught in DataLoader.path_dwim (len() on the tagged scalar),
    # printing "[ERROR]: Unexpected Exception..." + both tracebacks, rc=250
    # (live-verified vs 2.21.6, issues #934/#945/#1122).
    private def self.static_import_non_string_file_crash_render(type_name : String, section : Symbol) : String
      pkg = "/usr/local/lib/python3.13/dist-packages/ansible"
      # A scalar has no len(); a container reaches path_dwim's startswith
      # check instead and dies with AttributeError there (issue #3279).
      container = type_name.ends_with?("List") || type_name.ends_with?("Dict")
      len_event = "object of type '#{type_name}' has no len()"
      startswith_event = "'#{type_name}' object has no attribute 'startswith'"
      event = "Unexpected Exception, this is probably a bug: #{container ? startswith_event : len_event}"
      section_frames = case section
                       when :handlers
                         "  File \"#{pkg}/playbook/play.py\", line 205, in _load_handlers\n" \
                         "    load_list_of_blocks(ds=ds, play=self, use_handlers=True, variable_manager=self._variable_manager, loader=self._loader),\n" \
                         "#{trace_marks(4, 19, 99)}"
                       else
                         line, fn = case section
                                    when :pre_tasks  then {192, "_load_pre_tasks"}
                                    when :post_tasks then {195, "_load_post_tasks"}
                                    else                  {189, "_load_tasks"}
                                    end
                         "  File \"#{pkg}/playbook/play.py\", line #{line}, in #{fn}\n" \
                         "    return self._load(attr, ds)\n" \
                         "#{trace_marks(11, 10, 10)}" \
                         "  File \"#{pkg}/playbook/play.py\", line 184, in _load\n" \
                         "    return load_list_of_blocks(ds=ds, play=self, variable_manager=self._variable_manager, loader=self._loader)\n"
                       end
      String.build do |io|
        io << "[ERROR]: " << event << "\n\n"
        io << "Traceback (most recent call last):\n"
        io << trace_frame(pkg, "cli/__init__.py", 663, "cli_executor", "exit_code = cli.run()")
        io << trace_frame(pkg, "cli/playbook.py", 152, "run", "results = pbex.run()")
        io << trace_frame(pkg, "executor/playbook_executor.py", 100, "run", "pb = Playbook.load(playbook_path, variable_manager=self._variable_manager, loader=self._loader)")
        io << trace_frame(pkg, "playbook/__init__.py", 50, "load", "pb._load_playbook_data(file_name=file_name, variable_manager=variable_manager)")
        io << trace_marks(4, 22, 56)
        io << trace_frame(pkg, "playbook/__init__.py", 105, "_load_playbook_data", "entry_obj = Play.load(entry, variable_manager=variable_manager, loader=self._loader, vars=vars)")
        io << trace_frame(pkg, "playbook/play.py", 153, "load", "return p.load_data(data, variable_manager=variable_manager, loader=loader)")
        io << trace_marks(11, 11, 56)
        io << trace_frame(pkg, "playbook/base.py", 178, "load_data", "setattr(self, name, method(name, ds[name]))")
        io << trace_marks(24, 6, 16)
        io << section_frames
        io << "  File \"#{pkg}/playbook/helpers.py\", line 67, in load_list_of_blocks\n"
        io << "    Block.load(\n"
        io << trace_marks(4, 10, 1)
        io << "        b,\n"
        io << trace_marks(8, 0, 2)
        io << "    ...<6 lines>...\n"
        io << "        loader=loader,\n"
        io << trace_marks(8, 0, 14)
        io << "    )\n"
        io << trace_marks(4, 0, 1)
        io << trace_frame(pkg, "playbook/block.py", 88, "load", "return b.load_data(data, variable_manager=variable_manager, loader=loader)")
        io << trace_marks(11, 11, 56)
        io << trace_frame(pkg, "playbook/base.py", 178, "load_data", "setattr(self, name, method(name, ds[name]))")
        io << trace_marks(24, 6, 16)
        io << trace_frame(pkg, "playbook/block.py", 130, "_load_block", "return self._load(attr, ds)")
        io << trace_marks(11, 10, 10)
        io << "  File \"#{pkg}/playbook/block.py\", line 116, in _load\n"
        io << "    return load_list_of_tasks(\n"
        io << "        ds,\n"
        io << "    ...<6 lines>...\n"
        io << "        use_handlers=self._use_handlers,\n"
        io << "    )\n"
        io << trace_frame(pkg, "playbook/helpers.py", 207, "load_list_of_tasks", "include_file = loader.path_dwim(include_target)")
        if container
          io << trace_frame(pkg, "parsing/dataloader.py", 239, "path_dwim", "if given.startswith(os.path.sep) or given.startswith('~'):")
          io << trace_marks(7, 0, 16)
          io << "AttributeError: " << startswith_event << "\n\n"
        else
          io << trace_frame(pkg, "parsing/dataloader.py", 237, "path_dwim", "given = unquote(given)")
          io << trace_frame(pkg, "parsing/quoting.py", 27, "unquote", "if is_quoted(data):")
          io << trace_marks(7, 9, 6)
          io << trace_frame(pkg, "parsing/quoting.py", 22, "is_quoted", "return len(data) > 1 and data[0] == data[-1] and data[0] in ('\"', \"'\") and data[-2] != '\\\\'")
          io << trace_marks(11, 3, 6)
          io << "TypeError: " << len_event << "\n\n"
        end
        io << "The above exception was the direct cause of the following exception:\n\n"
        io << "Traceback (most recent call last):\n"
        io << trace_frame(pkg, "cli/__init__.py", 672, "cli_executor", "raise AnsibleError(\"Unexpected Exception, this is probably a bug.\") from ex")
        io << "ansible.errors.AnsibleError: " << event << "\n\n"
      end
    end

    private def self.trace_frame(pkg : String, rel : String, line : Int32, fn : String, source : String) : String
      "  File \"#{pkg}/#{rel}\", line #{line}, in #{fn}\n    #{source}\n"
    end

    private def self.trace_marks(indent : Int32, tildes : Int32, carets : Int32) : String
      " " * indent + ("~" * tildes) + ("^" * carets) + "\n"
    end

    # Stderr block for dynamic include_tasks: non-string `file:`: same uncaught
    # path_dwim TypeError after load+TASK banner, rc=250, no recap (issue #1125).
    # Strategy frame names the running strategy (linear/debug vs free/host_pinned,
    # live-verified vs 2.21.6, issue #1783).
    def self.include_tasks_non_string_file_crash_render(type_name : String, free_strategy : Bool = false) : String
      pkg = "/usr/local/lib/python3.13/dist-packages/ansible"
      container = type_name.ends_with?("List") || type_name.ends_with?("Dict")
      len_event = "object of type '#{type_name}' has no len()"
      startswith_event = "'#{type_name}' object has no attribute 'startswith'"
      event = "Unexpected Exception, this is probably a bug: #{container ? startswith_event : len_event}"
      String.build do |io|
        io << "[ERROR]: " << event << "\n\n"
        io << "Traceback (most recent call last):\n"
        io << trace_frame(pkg, "cli/__init__.py", 663, "cli_executor", "exit_code = cli.run()")
        io << trace_frame(pkg, "cli/playbook.py", 152, "run", "results = pbex.run()")
        io << trace_frame(pkg, "executor/playbook_executor.py", 179, "run", "result = self._tqm.run(play=play)")
        io << trace_frame(pkg, "executor/task_queue_manager.py", 403, "run", "play_return = strategy.run(iterator, play_context)")
        if free_strategy
          io << trace_frame(pkg, "plugins/strategy/free.py", 223, "run", "included_files = IncludedFile.process_include_results(\n        host_results,\n    ...<2 lines>...\n        variable_manager=self._variable_manager\n    )")
        else
          io << trace_frame(pkg, "plugins/strategy/linear.py", 241, "run", "included_files = IncludedFile.process_include_results(\n        results,\n    ...<2 lines>...\n        variable_manager=self._variable_manager\n    )")
        end
        io << trace_frame(pkg, "playbook/included_file.py", 196, "process_include_results", "include_file = loader.path_dwim(include_utr.include_file)")
        if container
          io << trace_frame(pkg, "parsing/dataloader.py", 239, "path_dwim", "if given.startswith(os.path.sep) or given.startswith('~'):")
          io << trace_marks(7, 0, 16)
          io << "AttributeError: " << startswith_event << "\n\n"
        else
          io << trace_frame(pkg, "parsing/dataloader.py", 237, "path_dwim", "given = unquote(given)")
          io << trace_frame(pkg, "parsing/quoting.py", 27, "unquote", "if is_quoted(data):")
          io << trace_marks(7, 9, 6)
          io << trace_frame(pkg, "parsing/quoting.py", 22, "is_quoted", "return len(data) > 1 and data[0] == data[-1] and data[0] in ('\"', \"'\") and data[-2] != '\\\\'")
          io << trace_marks(11, 3, 6)
          io << "TypeError: " << len_event << "\n\n"
        end
        io << "The above exception was the direct cause of the following exception:\n\n"
        io << "Traceback (most recent call last):\n"
        io << trace_frame(pkg, "cli/__init__.py", 672, "cli_executor", "raise AnsibleError(\"Unexpected Exception, this is probably a bug.\") from ex")
        io << "ansible.errors.AnsibleError: " << event << "\n\n"
      end
    end

    # The native value of an include directive's file path when the
    # playbook wrote it as a non-string YAML literal (`file: 21`), or nil
    # when it was an ordinary string (the common case) or a shape this
    # engine soft-skips. Ansible keeps the literal's own type all the
    # way to the fatal dump it prints when the file is missing
    # (`"include": 21`), so the value has to survive alongside the
    # stringified path the file is actually resolved from.
    private def self.include_file_native_value(merged : Hash(String, YAML::Any)) : JSON::Any?
      file_yaml = merged["_raw_params"]? || merged["file"]?
      return nil unless file_yaml
      case file_yaml.raw
      when Int64, Float64, Bool then JSON::Any.new(file_yaml.raw.as(Int64 | Float64 | Bool))
      when Array                then JSON::Any.new(JSON.parse(file_yaml.to_json).as_a)
      when Hash                 then JSON::Any.new(JSON.parse(file_yaml.to_json).as_h)
      end
    end

    @@ignored_empty_task_args_deprecations = Set(String).new
    IGNORED_EMPTY_TASK_ARGS_MUTEX = Mutex.new

    # ModuleArgsParser's task `args:` keyword handling shared by every task
    # form: a mapping is merged (include-family callers fold it into the
    # directive's args, directive wins - issue #2921), a whole-template
    # string stays templated, null is ignored with real's deprecation, and
    # anything else is the args-keyword parse refusal.
    private def self.task_args_keyword_merged(task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, task_prefix : String) : Hash(String, YAML::Any)
      merged = Hash(String, YAML::Any).new
      sibling = task_hash["args"]?
      return merged unless sibling
      if dict = sibling.as_h?
        dict.each { |key, value| merged[key.to_s] = value }
      elsif sibling.raw.nil?
        warn_ignored_empty_task_args(source_file, source_map, task_prefix)
      elsif (string_value = sibling.as_s?) && starts_and_ends_with_jinja_delimiters?(string_value)
        merged["_variable_params"] = sibling
      else
        raise_task_args_keyword_error(source_file, source_map, task_prefix)
      end
      merged
    end

    # Validates a non-include task's sibling `args:` keyword; its mapping is
    # merged later by build_parsed_task, so only the shape/refusal and null
    # deprecation side effects matter here.
    private def self.validate_task_args_keyword(task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, task_prefix : String) : Nil
      task_args_keyword_merged(task_hash, source_file, source_map, task_prefix)
    end

    # Real warns "Ignoring empty task `args` keyword." (a deprecation, cosmetic
    # tier) with the task mapping's Origin and the usual help paragraph, then
    # loads as if the key were absent.
    private def self.warn_ignored_empty_task_args(source_file : String?, source_map : YamlSourceMap?, task_prefix : String) : Nil
      return unless Krikri::DeprecationHint.enabled?
      text = String.build do |io|
        io << "[DEPRECATION WARNING]: Ignoring empty task `args` keyword. This feature will be removed from ansible-core version 2.23.\n"
        pos = source_map.try(&.at?(task_prefix))
        io << deprecation_origin_excerpt(source_file, source_file.try { |path| File.file?(path) ? source_lines(path) : nil }, pos)
        io << "A mapping or template which resolves to a mapping is required.\n"
        io << "\n"
      end
      emitted = false
      IGNORED_EMPTY_TASK_ARGS_MUTEX.synchronize do
        if @@ignored_empty_task_args_deprecations.add?(text)
          Krikri::DeprecationHint.print_hint_once
          emitted = true
        end
      end
      STDERR.puts text if emitted
    end

    # The include family's sibling `args:` handling (same contract as above,
    # keyed from the parser's source prefix/index pair).
    private def self.sibling_include_args(task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Hash(String, YAML::Any)
      task_args_keyword_merged(task_hash, source_file, source_map, task_source_prefix(source_prefix, source_index))
    end

    # The directive's own arguments with the sibling `args:` folded in, for
    # include_tasks:/import_tasks: (whose argument set is a plain mapping).
    private def self.include_merged_args(value : YAML::Any, task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Hash(String, YAML::Any)
      merged = sibling_include_args(task_hash, source_file, source_map, source_prefix, source_index)
      if dict = value.as_h?
        dict.each { |key, item| merged[key.to_s] = item }
      elsif value.as_s?
        # A free-form include's whole value is its `_raw_params` file.
        merged["_raw_params"] = value
      end
      merged
    end

    # The same merge for include_role:/import_role:, whose arguments were
    # already normalized into a mapping by normalize_include_role_args.
    private def self.include_role_merged_args(role_args : Hash(YAML::Any, YAML::Any), task_hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : Hash(YAML::Any, YAML::Any)
      sibling = sibling_include_args(task_hash, source_file, source_map, source_prefix, source_index)
      return role_args if sibling.empty?
      merged = role_args.dup
      sibling.each do |key, item|
        yaml_key = YAML::Any.new(key)
        merged[yaml_key] = item unless merged.has_key?(yaml_key)
      end
      merged
    end

    # Real's mod_args refusal for a sibling `args:` that is neither a
    # mapping nor a whole template: the args VALUE's own Origin, then the
    # exception's help text after a blank line (live-verified vs 2.21.6).
    private def self.raise_task_args_keyword_error(source_file : String?, source_map : YamlSourceMap?, task_prefix : String) : Nil
      context = if (path = source_file) && (pos = source_map.try(&.at?("#{task_prefix}/args"))) && File.file?(path)
                  if json_source_without_positions?(path)
                    "Origin: #{File.expand_path(path)}"
                  else
                    ErrorBlock.origin_context(File.expand_path(path), pos[0], pos[1])
                  end
                end
      node = ErrorBlock::Node.new(
        "The value of the task `args` keyword is invalid.",
        source_context: context,
        help_text: "A mapping or template which resolves to a mapping is required.")
      raise IncludeDirectiveError.new("[ERROR]: " + ErrorBlock.format_event(node))
    end

    # TaskInclude.check_options at LOAD, in source order (unknown options, file
    # presence, apply:). Validates the sibling-args-merged set (issue #2921).
    # Returns nil for non-scalar file: (legacy soft path; real stringifies).
    private def self.validate_task_include_options(action : String, value : YAML::Any, merged : Hash(String, YAML::Any), source_file : String?, source_map : YamlSourceMap?, source_prefix : String, source_index : Int32) : String?
      # mod_args refuses a non-string, non-mapping free-form value
      # outright (`import_tasks: 5` - live-verified vs 2.19.11, rc=4).
      unless value.as_h? || value.as_s? || value.raw.nil?
        if type_name = unexpected_meta_param_type(value)
          raise_include_directive_error(
            unexpected_parameter_message(type_name),
            true, source_file, source_map, source_prefix, source_index)
        end
      end

      bad_opts = merged.keys.reject { |key| {"file", "_raw_params", "apply"}.includes?(key) }
      unless bad_opts.empty?
        raise_include_directive_error(
          "Invalid options for #{action}: #{bad_opts.join(",")}",
          true, source_file, source_map, source_prefix, source_index)
      end

      # Real: `if not task.args.get('_raw_params'): task.args['_raw_params']
      # = task.args.pop('file', None)` - an explicit _raw_params wins over
      # file:, and a falsy one (the empty string) falls through to the one
      # the sibling `args:` supplied.
      file_yaml = merged["_raw_params"]?
      file_yaml = nil unless include_arg_truthy?(file_yaml)
      file_yaml ||= merged["file"]?
      unless file_yaml && include_arg_truthy?(file_yaml)
        raise_include_directive_error(
          "No file specified for #{action}",
          true, source_file, source_map, source_prefix, source_index)
      end

      if apply_yaml = merged["apply"]?
        # Real: `apply_attrs and task.action not in C._ACTION_INCLUDE_
        # TASKS` - that set contains only include_tasks variants, so
        # apply: on import_tasks is refused outright even when it IS a
        # dict (live-verified vs 2.19.11).
        is_tasks_include = action.ends_with?("include_tasks")
        if include_arg_truthy?(apply_yaml) && !is_tasks_include
          raise_include_directive_error(
            "Invalid options for #{action}: apply",
            true, source_file, source_map, source_prefix, source_index)
        elsif !apply_yaml.as_h?
          raise_include_directive_error(
            "Expected a dict for apply but got <class '#{include_arg_type_name(apply_yaml)}'> instead",
            true, source_file, source_map, source_prefix, source_index)
        end
      end

      case raw = file_yaml.raw
      when String  then raw
      when Int64   then raw.to_s
      when Float64 then raw.to_s
      when Bool    then python_bool_text(raw)
      end
    end

    # A parse-time task error with source context, in ansible-core's
    # _error_utils.SourceContext layout: "[ERROR]: <msg>", "Origin:
    # <abs path>:<line>:<col>", a blank line, then the two preceding
    # source lines + the target line (right-aligned line-number labels,
    # tabs echoed as spaces) and a caret under the column. Best-effort:
    # without a source position only the [ERROR] line is rendered.
    # Same render as origin_error_render, but pointed at an EXPLICIT
    # source position instead of a task-prefix lookup - for errors whose
    # Origin is a specific sibling KEY inside the task (the `static:`
    # attribute refusal points at the static: line itself, not the task).
    # Public (not private) because RoleLoader's meta/main.yml dependency
    # not-found raise builds its Origin block from the declaring role's
    # meta file, outside this class (issue #12).
    def self.origin_error_render_at(message : String, path : String?, source_map : YamlSourceMap?, pos : YamlSourceMap::Pos?) : String
      String.build do |io|
        io << "[ERROR]: " << message << "\n"
        if path && pos && File.file?(path)
          if json_source_without_positions?(path)
            io << "Origin: " << File.expand_path(path) << "\n"
          else
            line, col = pos
            io << ErrorBlock.origin_context(File.expand_path(path), line, col) << "\n"
          end
        end
        io << "\n"
      end
    end

    # RoleInclude.load's "Invalid role definition." stderr block for a
    # `roles:` entry that is neither a string nor a mapping (issue #2839).
    # Real builds it from the offending VALUE's own tag: untagged values
    # (a null, whose SourceContext.from_value returns None, and a bool,
    # which rides no _AnsibleTagged class) render no excerpt, with the
    # null case dropping the Origin block entirely and the bool case
    # naming itself as <unknown> plus its Python repr; everything else
    # points at the value token. Public because RoleLoader's roles:-entry
    # parser builds the block outside this class.
    def self.role_definition_error_render(entry : YAML::Any, path : String?, source_map : YamlSourceMap?, prefix : String?) : String
      raw = entry.raw
      return "[ERROR]: Invalid role definition.\n" if raw.nil?
      if raw.is_a?(Bool)
        return "[ERROR]: Invalid role definition.\n#{unknown_bool_origin(raw)}\n\n"
      end
      if prefix && source_map && (pos = source_map.at?(prefix))
        return origin_error_render_at("Invalid role definition.", path, source_map, pos)
      end
      if path && File.file?(path) && json_source_without_positions?(path)
        return "[ERROR]: Invalid role definition.\nOrigin: #{File.expand_path(path)}\n\n"
      end
      "[ERROR]: Invalid role definition.\n#{unknown_origin_excerpt(include_role_bad_name_repr(entry))}\n\n"
    end

    # ansible-core's own from_yaml (parsing/utils/yaml.py) tries
    # `json.loads` on the whole file BEFORE its YAML parser, so a task
    # file that parses as JSON (the flow-style `[{...}, {...}]` form some
    # roles ship - ajtalla.kafka) gets ONLY the file-level Origin tag with
    # no per-node line/column. Every task-level error anchored there then
    # renders as the bare path with no :line:col and no excerpt/caret,
    # while the identical error in block-style YAML reports the node
    # position + caret (live-verified vs 2.19.11: the same removed
    # `include:` in a role's main.yaml prints `Origin: <path>` when the
    # file is JSON and `2:3` + caret when it is YAML - issue #880).
    # krikri's libyaml source map records positions for JSON flow style
    # too, so this check replicates real's position loss instead.
    private def self.json_source_without_positions?(path : String) : Bool
      ErrorBlock.positionless_source?(path)
    end

    # ansible-core's Base._load_vars refuses a non-mapping (non-null)
    # `vars:` on ANY playbook object at load time - the class name in the
    # message is the loading object's own ("Vars in a Task must be
    # specified as a dictionary."), the Origin points at the `vars:` key's
    # VALUE node (the first `-` for a sequence, the scalar start for a
    # scalar), live-verified vs 2.19.11. The source map records value
    # positions, so the direct at? lookup needs no key walk-back; without
    # a mapped position the Origin block is simply omitted.
    private def self.raise_non_dict_vars(kind : String, source_file : String?, source_map : YamlSourceMap?, prefix : String) : Nil
      pos = source_map.try(&.at?("#{prefix}/vars"))
      message = "Vars in a #{kind} must be specified as a dictionary."
      render = pos ? origin_error_render_at(message, source_file, source_map, pos) : "[ERROR]: #{message}\n\n"
      raise NonDictVarsError.new(render)
    end
  end
end
