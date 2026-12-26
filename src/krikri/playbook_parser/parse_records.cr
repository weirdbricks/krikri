require "../playbook_parser"

module Krikri
  # A `block:`'s own `when:` clauses as the tasks nested inside it - and the
  # tasks its dynamic includes load at run time - evaluate them. See
  # Task#block_inherited_when.
  record ResolvedTaskModule,
    as_written_module_name : String,
    resolved_module_name : String?,
    unavailable_module_name : String?,
    directive_module_unresolvable : Bool

  record TaskDeprecationInfo,
    task_collections : Array(String),
    directive_deprecation_spelling : String?,
    directive_deprecation_origin : String?,
    module_deprecation_spelling : String?

  record SelectedModule,
    module_name : String?,
    module_params : YAML::Any?,
    is_local_action : Bool,
    action_directive_form : Bool,
    mapping_module_origin : {Int32, Int32}?,
    templated_action_string : String?,
    templated_action_site : {String, Int32, Int32}?

  # The shared parse-path bundle (issue #3282): every task/play helper
  # used to thread play/file_dir/known_vars/role_path/playbook_dir/
  # source_file/source_map/source_prefix/handler (+ the per-task index)
  # as 10-13 positional arguments, and several call sites passed
  # playbook_dir twice (once as file_dir, once as playbook_dir), easy to
  # desync. One record now travels instead; `with` derives the per-call
  # variants (child file, block known-vars, per-task index). A nil
  # argument to `with` keeps the current value; that is only ever
  # exercised where the caller wants the ambient value anyway (block
  # children inherit role_path/playbook_dir/source_file/source_map/
  # handler untouched, and their known_vars is the block's merged vars
  # built fresh - never another context's). No call site needs to
  # clear a field back to nil: a child file (in_file) always sets a
  # fresh source_file/source_map and resets source_prefix/index. The public
  # `parse_tasks` signature is unchanged (external callers in
  # role_loader/task_executor keep working); internal call sites use
  # the context form. `play` is carried for completeness (helpers that
  # take it explicitly today keep doing so - it is the one field some
  # paths genuinely swap, e.g. a play parsed mid-import).
  record ParseContext,
    play : Play? = nil,
    file_dir : String = "",
    known_vars : Hash(String, JSON::Any)? = nil,
    role_path : String? = nil,
    playbook_dir : String? = nil,
    source_file : String? = nil,
    source_map : YamlSourceMap? = nil,
    source_prefix : String = "",
    handler : Bool = false,
    source_index : Int32 = 0 do
    def handler? : Bool
      handler
    end

    def with(
      file_dir : String? = nil,
      known_vars : Hash(String, JSON::Any)? = nil,
      role_path : String? = nil,
      playbook_dir : String? = nil,
      source_file : String? = nil,
      source_map : YamlSourceMap? = nil,
      source_prefix : String? = nil,
      handler : Bool? = nil,
      source_index : Int32? = nil,
    ) : ParseContext
      ParseContext.new(
        play: play,
        file_dir: file_dir || self.file_dir,
        known_vars: known_vars || self.known_vars,
        role_path: role_path || self.role_path,
        playbook_dir: playbook_dir || self.playbook_dir,
        source_file: source_file || self.source_file,
        source_map: source_map || self.source_map,
        source_prefix: source_prefix || self.source_prefix,
        handler: handler.nil? ? self.handler : handler.as(Bool),
        source_index: source_index || self.source_index)
    end

    # The context for tasks parsed from a DIFFERENT file than this one
    # (a static import_tasks: splice): fresh file_dir/source_file/
    # source_map, the child file's own source prefix (""), and the
    # per-task index reset - everything except play/role_path/
    # playbook_dir/handler carries over.
    def in_file(
      file_dir : String,
      known_vars : Hash(String, JSON::Any)? = nil,
      source_file : String? = nil,
      source_map : YamlSourceMap? = nil,
    ) : ParseContext
      ParseContext.new(
        play: play,
        file_dir: file_dir,
        known_vars: known_vars,
        role_path: role_path,
        playbook_dir: playbook_dir,
        source_file: source_file,
        source_map: source_map,
        source_prefix: "",
        handler: handler,
        source_index: 0)
    end
  end

  record BlockInheritedWhen,
    condition : String,
    conditions : Array(String),
    origins : Hash(String, {String, Int32, Int32})?

  # One literally-written task arg, kept with its YAML type for the typed
  # plugin `args` copy (issue #1758); `wire` is the post-parse params text
  # (staleness guard). value = native value when template-free; members =
  # flat-list member texts (#typed_plugin_param); container = templated dict/list.
  record LiteralParam,
    wire : String,
    value : JSON::Any? = nil,
    members : Array(String)? = nil,
    container : Bool = false

  # One boolean/choice keyword as a task sees it through the parent chain
  # (play, block, import line, its own mapping): *value* is the refused
  # text, or nil when the nearest writer's value is fine and so shadows an
  # unconvertible one further out. *origin* is the writer's value token,
  # nil when the task wrote it itself.
  record InheritedKeyword, value : String?, origin : {String, Int32, Int32}?

  # Keyword sub-structs extracted from Task (issue #3283): each family
  # keeps its fields/defaults in one place; Task exposes only task.<family>_kw.
  class PortKeywords
    property value : Int32? = nil
    property expr : String? = nil
    property invalid : String? = nil
    property origin : {String, Int32, Int32}? = nil
    property inherited_value : Int32? = nil
    property inherited_expr : String? = nil
    property inherited_invalid : String? = nil
    property inherited_origin : {String, Int32, Int32}? = nil
  end

  class TimeoutKeywords
    property value : Int64? = nil
    property expr : String? = nil
    property invalid : String? = nil
    property origin : {String, Int32, Int32}? = nil
    property inherited_value : Int64? = nil
    property inherited_expr : String? = nil
    property inherited_invalid : String? = nil
    property inherited_origin : {String, Int32, Int32}? = nil
  end

  class IgnoreErrorsKeywords
    property? value : Bool = false
    property? explicit : Bool = false
    property expr : String?
    property invalid : String? = nil
    property? inherited_value : Bool = false
    property inherited_expr : String? = nil
    property inherited_invalid : String? = nil
    property? inherited_set : Bool = false
  end

  class CheckModeKeywords
    property? value : Bool?
    property expr : String?
    property inherited_value : Bool? = nil
    property inherited_expr : String? = nil
    property invalid : String?
  end

  class DiffModeKeywords
    property? value : Bool?
    property expr : String?
    property inherited_value : Bool? = nil
    property inherited_expr : String? = nil
    property invalid : String?
  end

  class BecomeKeywords
    property? value : Bool = false
    property expr : String?
    property invalid : String? = nil
    property? explicit : Bool = false
    property? inherited_value : Bool = false
    property inherited_expr : String? = nil
    property user : String?
    property flags : String?
    property method : String?
    property inherited_user : String? = nil
    property inherited_flags : String? = nil
    property inherited_method : String? = nil
  end

  class LoopKeywords
    property items : Array(JSON::Any)?
    property? items_needs_flatten : Bool = false
    property fileglob : Array(String)?
    property file : Array(String)?
    property first_found : Array(String)?
    property? first_found_skip : Bool = false
    property? first_found_string_form : Bool = false
    property first_found_paths : Array(String)?
    property template_kind : String?
    property literal_kind : String?
    property template : String?
    property sequence_terms : Array(String)?
    property? sequence_scalar : Bool = false
    property sequence_type_error : String?
    property? template_array_wrapped : Bool = false
    property flattened : Array(JSON::Any)?
    property nested_sources : Array(String)?
    property together_sources : Array(String)?
    property dict_terms : JSON::Any?
    property subelements_list : String?
    property subelements_key : String?
    property subelements_literal : JSON::Any?
    property subelements_terms : Array(JSON::Any)?
    property? subelements_scalar : Bool = false
    property filetree : Array(String)?
    property lookup_plugin : String?
    property lookup_terms : Array(JSON::Any)?
    property? lookup_scalar : Bool = false
    property var : String?
    property inherited_item_fact : {String, Array(Array(String))}? = nil
    property label : String?
    property? extended : Bool = false
  end

  class IncludeVarsKeywords
    property file : String?
    property name : String?
    property hash_behaviour : String?
    property origin_key : String?
    property dir : String?
    property depth : String?
    property files_matching : String?
    property ignore_files : Array(String)?
    property ignore_unknown_extensions : Bool?
    property extensions : Array(String)?
    property? extensions_type_error : Bool = false
    property? ignore_files_string_deprecated : Bool = false
    property invalid_arg : String?
    property? mixed : Bool = false
    property file_type_error : String?
    property dir_type_error : String?
  end

  class IncludeRoleKeywords
    property name : String?
    property vars : Hash(String, JSON::Any)?
    property dir : String?
    property tasks_from : String?
    property vars_from : String?
    property defaults_from : String?
    property handlers_from : String?
    property collections : Array(String)?
    property default_collection : String?
    property name_origin : {Int32, Int32}?
    property loop_item_origins : Array({Int32, Int32})?
    property bool_failure : RoleBoolKeywords::Failure?
    property nonstring_name : JSON::Any?
    property args : Hash(String, JSON::Any)?
    property public : Bool?
    property public_tmpl : String?
    property allow_duplicates : Bool?
    property allow_duplicates_tmpl : String?
  end

  class ValidateArgumentSpecKeywords
    property c_options : Hash(String, JSON::Any)?
    property? c_auto_name : Bool = false
    property? c_inline : Bool = false
    property c_raw_options : String?
    property c_non_dict_type : String?
    property c_provided : Hash(String, JSON::Any)?
    property c_raw_provided : String?
    property c_non_dict_provided_type : String?
    property c_missing_args : Hash(String, JSON::Any)?
    property c_context : Hash(String, JSON::Any)?
    property c_spec_file : String?
    property? c_play : Bool = false
  end
end
