require "json"

module Krikri
  # community.general's merge_variables lookup (the release krikri pins,
  # 12.5.0), shared by the hand-rolled evaluator and krikri-jinja. Values
  # stay JSON::Any so each engine hands in its own variable scope; each wraps
  # an Error as "The lookup plugin 'community.general.merge_variables'
  # failed: <message>".
  #
  # The plugin collects every variable name matching the pattern(s), sorts
  # them, and merges their values in that order. It refuses any value that is
  # not a list or a dict, and refuses a sequence that mixes the two kinds -
  # both checks fail the task in real (issue #2763) where krikri merged
  # whatever it found.
  #
  # Every merge option 12.5.0 added is modelled here (issue #2809).
  # `override` (issue #2799) decides what happens to a key two values define:
  # the default `error` fails the merge, `warn` prints ansible's "[WARNING]:
  # The key ..." line, `ignore` says nothing, and both non-error modes keep
  # the later value. A key is only an override when the two values are of
  # unrelated types or when both are scalars whose values differ - a dict
  # replaced by a merged dict, or a list appended to, is the merge itself.
  # `dict_merge`/`list_merge` pick the strategy for a pair of the same type,
  # `type_conflict_merge`/`default_merge` for unrelated types and everything
  # else, and `list_transformations` rewrites every list result (dedup,
  # flatten). Real declares the four strategy options with `choices`, so
  # ansible-core's config manager rejects any other value before the plugin
  # body runs, in the DOCUMENTATION order it walks them.
  #
  # `pattern_type` (issue #2817) is the other choice option, and the one the
  # config manager walks FIRST: real defaults it to regex, and a value outside
  # prefix/suffix/regex must be refused before any merge option is looked at.
  # `groups` (also #2817) switches the whole lookup from the calling host's
  # own scope to a cross-host one: real walks `hostvars` in inventory order
  # and folds the matching variables of every host whose `group_names`
  # intersects the option into ONE running result, with the merge strategies
  # applied between hosts exactly as between variables.
  module MergeVariablesLookup
    class Error < Exception
      # Set when ansible-core's config manager rejected the option value: the
      # message is its first sentence and this tail is what real renders as
      # its own innermost cause stanza ("Valid values are: ...").
      property help_text : String?
    end

    # The option label ansible-core's config manager prints in every option
    # rejection; the collection FQCN is how it names the plugin.
    CONFIG_LABEL = "for 'ansible_collections.community.general.plugins.lookup.merge_variables' lookup plugin"

    OVERRIDE_BEHAVIORS = ["error", "warn", "ignore"]
    DICT_MERGE_CHOICES = ["deep", "shallow", "replace", "keep"]
    LIST_MERGE_CHOICES = ["replace", "keep", "append", "prepend", "merge"]
    BASE_MERGE_CHOICES = ["replace", "keep"]

    # pattern_type's choices, in real's DOCUMENTATION order.
    PATTERN_TYPES = ["prefix", "suffix", "regex"]

    # The choice options ansible-core's config manager validates, in the
    # DOCUMENTATION order it walks them - when a playbook passes more than
    # one invalid value, the first one in this order is the one that fails.
    CHOICE_OPTIONS = [
      {"pattern_type", PATTERN_TYPES},
      {"override", OVERRIDE_BEHAVIORS},
      {"dict_merge", DICT_MERGE_CHOICES},
      {"list_merge", LIST_MERGE_CHOICES},
      {"type_conflict_merge", BASE_MERGE_CHOICES},
      {"default_merge", BASE_MERGE_CHOICES},
    ]

    # One entry of `list_transformations`. Real's Flatten takes no options at
    # all, so only dedup reads `keep`.
    struct Transformation
      getter name : String
      getter keep : String

      def initialize(@name : String, @keep : String = "first")
      end
    end

    # The validated merge options. `transformations` stays raw JSON because
    # real builds its Transformation objects inside the per-term merge, after
    # the initial value's type check - so a bad entry is rejected later than
    # the choice options, and as a plain plugin error rather than a
    # config-manager one.
    struct Options
      getter pattern_type : String
      getter override : String
      getter groups : Array(JSON::Any)
      getter dict_merge : String
      getter list_merge : String
      getter type_conflict_merge : String
      getter default_merge : String
      getter transformations : Array(JSON::Any)

      def initialize(@pattern_type : String, @override : String, @groups : Array(JSON::Any),
                     @dict_merge : String, @list_merge : String,
                     @type_conflict_merge : String, @default_merge : String,
                     @transformations : Array(JSON::Any))
      end
    end

    # The built merger: real's ObjectMerger instance state plus the warning
    # sink, threaded through the recursion. The options matter because
    # strategy dispatch reads them at every level.
    private struct Merger
      getter options : Options
      getter transformations : Array(Transformation)
      getter warning_sink : Proc(String, Nil)?

      def initialize(@options : Options, @transformations : Array(Transformation),
                     @warning_sink : Proc(String, Nil)?)
      end
    end

    # Mirror of real's `set_options(direct=kwargs)`: every option is checked
    # before the plugin body runs, so an invalid value fails even when the
    # term list is empty. Each argument is the option's already-rendered
    # value, nil for one the playbook never passed and a JSON null for an
    # explicit `none` - real's ensure_type returns None for either, which
    # then falls through to the option's default.
    def self.build_options(raw_pattern_type : JSON::Any?, raw_override : JSON::Any?,
                           raw_groups : JSON::Any?, raw_dict_merge : JSON::Any?,
                           raw_list_merge : JSON::Any?, raw_type_conflict_merge : JSON::Any?,
                           raw_default_merge : JSON::Any?,
                           raw_list_transformations : JSON::Any?) : Options
      # Walked in real's DOCUMENTATION order: pattern_type is declared above
      # override, which is above groups.
      pattern_type = choice_option("pattern_type", PATTERN_TYPES, "regex", raw_pattern_type)
      override = choice_option("override", OVERRIDE_BEHAVIORS, "error", raw_override)
      groups = list_option("groups", raw_groups)
      dict_merge = choice_option("dict_merge", DICT_MERGE_CHOICES, "deep", raw_dict_merge)
      list_merge = choice_option("list_merge", LIST_MERGE_CHOICES, "append", raw_list_merge)
      type_conflict_merge = choice_option("type_conflict_merge", BASE_MERGE_CHOICES, "replace", raw_type_conflict_merge)
      default_merge = choice_option("default_merge", BASE_MERGE_CHOICES, "replace", raw_default_merge)
      transformations = list_option("list_transformations", raw_list_transformations)
      Options.new(pattern_type, override, groups, dict_merge, list_merge, type_conflict_merge,
        default_merge, transformations)
    end

    # The four strategy options are `type: str`, so a non-string scalar is
    # stringified by ensure_type before the choices check ('5' fails, 'True'
    # fails); a container fails ensure_type itself.
    private def self.choice_option(name : String, choices : Array(String), default : String,
                                   raw : JSON::Any?) : String
      return default if raw.nil?
      raw_value = raw.raw
      return default if raw_value.nil?
      value = case raw_value
              when String      then raw_value
              when Hash, Array then raise Error.new(type_rejection(name, "str", raw))
              else                  python_str(raw)
              end
      return value if choices.includes?(value)
      error = Error.new("Invalid value '#{value}' for config '#{name}' #{CONFIG_LABEL}.")
      error.help_text = "Valid values are: #{choices.join(", ")}"
      raise error
    end

    # list_transformations is `type: list, elements: raw` and groups is
    # `type: list, elements: str`: a plain string is split on commas with
    # each item unquoted, a list is taken as it is, and anything else fails
    # ensure_type. Real does not coerce a list's own elements (a non-string
    # groups entry is compared as-is and matches no group name).
    private def self.list_option(name : String, raw : JSON::Any?) : Array(JSON::Any)
      return [] of JSON::Any if raw.nil?
      case raw_value = raw.raw
      when Nil    then [] of JSON::Any
      when Array  then raw_value.dup
      when String then raw_value.split(',').map { |item| JSON::Any.new(unquote(item.strip)) }
      else             raise Error.new(type_rejection(name, "list", raw))
      end
    end

    # ansible-core wraps an ensure_type failure as "Config '<option>' for
    # '<plugin>' lookup plugin from 'Direct' has an invalid value." and its
    # error rendering folds the converter's own ValueError in after a colon -
    # with no "Valid values" tail, unlike the choices rejection above.
    private def self.type_rejection(name : String, expected : String, raw : JSON::Any) : String
      "Config '#{name}' #{CONFIG_LABEL} from 'Direct' has an invalid value: " \
      "Invalid value provided for '#{expected}': #{python_str(raw)}"
    end

    private def self.unquote(text : String) : String
      if text.size >= 2 &&
         ((text.starts_with?('"') && text.ends_with?('"')) || (text.starts_with?('\'') && text.ends_with?('\'')))
        text[1..-2]
      else
        text
      end
    end

    # krikri-jinja wraps a lookup failure in a TemplateError, so the render
    # chain only gets the message text back and cannot see help_text. Rebuild
    # the tail real prints as the failure's innermost stanza from the message;
    # real's innermost stanza is the option error alone, without the plugin
    # wrapper sentence.
    def self.config_cause_record(message : String) : String?
      detail = message.sub(/\AThe lookup plugin '[^']+' failed: /, "")
      CHOICE_OPTIONS.each do |name, choices|
        label = "for config '#{name}' #{CONFIG_LABEL}."
        next unless detail.ends_with?(label)
        return "#{detail} Valid values are: #{choices.join(", ")}"
      end
      nil
    end

    # *vars* is the whole variable scope, *patterns* the term list and
    # *initial* the already-rendered initial_value (nil when absent, as is a
    # JSON null: real's get_option returns None for both). The result is nil
    # when nothing matched and no initial value was given. *options* carries
    # the validated merge options; *warning_sink* receives the override=warn
    # texts, which the engines print the way real's Display does.
    #
    # Without `groups` the calling host's own scope is merged. With it, real
    # walks `hostvars` in inventory order and folds each allowed host's
    # scope into one running result, so a bad initial_value or an unknown
    # transformation only fails when at least one host passes the group
    # filter; merge_scope is therefore called per host, and each call
    # re-checks the initial value and rebuilds the merger like real's
    # per-host _merge_vars.
    def self.evaluate(vars : Hash(String, JSON::Any), patterns : Array(String),
                      initial : JSON::Any?, options : Options,
                      warning_sink : Proc(String, Nil)? = nil) : JSON::Any?
      return merge_scope(vars, patterns, initial, options, warning_sink) if options.groups.empty?

      hostvars = vars["hostvars"]?.try(&.as_h?)
      return initial if hostvars.nil?
      result = initial
      hostvars.each_value do |host_vars|
        entry = host_vars.as_h?
        next unless entry
        group_names = entry["group_names"]?.try(&.as_a?) || [] of JSON::Any
        next unless host_in_groups?(group_names, options.groups)
        scope = entry.dup
        # Real re-adds hostvars to every host's scope, so a pattern matching
        # `hostvars` itself still resolves during the per-host merge.
        scope["hostvars"] = JSON::Any.new(hostvars)
        result = merge_scope(scope, patterns, result, options, warning_sink)
      end
      result
    end

    # Real's _is_host_in_allowed_groups: "all" admits every host outright,
    # otherwise any of the host's own group names has to be listed. A
    # non-string entry never matches, because real's `in` compares it as-is.
    private def self.host_in_groups?(group_names : Array(JSON::Any), groups : Array(JSON::Any)) : Bool
      return true if groups.any? { |group| group.as_s? == "all" }
      group_names.any? do |host_group|
        name = host_group.as_s?
        !name.nil? && groups.any? { |group| group.as_s? == name }
      end
    end

    private def self.merge_scope(scope : Hash(String, JSON::Any), patterns : Array(String),
                                 initial : JSON::Any?, options : Options,
                                 warning_sink : Proc(String, Nil)?) : JSON::Any?
      initial = nil if initial.try { |value| value.raw.nil? }
      # Real verifies the initial value's type BEFORE walking the matches, so
      # a bad initial_value fails even when no variable matches.
      previous_type = initial.try { |value| verify_and_get_type(value) }
      result = initial
      # Real builds the merger per term, after the initial value's check and
      # before any variable is considered, so an unknown transformation fails
      # even when nothing matches - but only when a term was given at all.
      merger = Merger.new(options, build_transformations(options.transformations), warning_sink)

      scope.keys.select { |name| matches?(name, options.pattern_type, patterns) }.sort!.each do |name|
        value = scope[name]
        type = verify_and_get_type(value)
        if previous_type.nil?
          previous_type = type
        elsif previous_type != type
          raise Error.new("Unable to merge, not all variables are of the same type")
        end
        if result.nil?
          # Without an initial value the first match seeds the result, which
          # real does without merging it (merger.merge needs a left side) -
          # so the list transformations do not run on that value either.
          result = value
        else
          # Real builds this path once per variable and threads it through
          # the whole merge, appending keys without popping them, so a second
          # conflicting sibling reports the first one's key too
          # ("f_b.k.s"). The message must match, oddity included.
          result = merge_top(merger, [name], result, value)
        end
      end

      result
    end

    private def self.verify_and_get_type(value : JSON::Any) : String
      case value.raw
      when Array then "list"
      when Hash  then "dict"
      else
        raise Error.new("Not supported type detected, variable must be a list or a dict: '#{python_str(value)}'")
      end
    end

    # Real builds one transformation object per entry. An unknown name or a
    # bad entry is a plain AnsibleError, and get_option does not validate the
    # suboptions either, so a dict without `name` surfaces Python's own
    # KeyError text from the plugin body.
    private def self.build_transformations(entries : Array(JSON::Any)) : Array(Transformation)
      entries.map do |entry|
        case value = entry.raw
        when String
          Transformation.new(transformation_name(value))
        when Hash
          raise Error.new("'name'") unless value.has_key?("name")
          name = value["name"]
          keep = "first"
          if options = value["options"]?.try(&.as_h?)
            if keep_raw = options["keep"]?
              keep = keep_raw.raw.is_a?(String) ? keep_raw.as_s : python_str(keep_raw)
            end
          end
          transformation = name.raw.is_a?(String) ? name.as_s : python_str(name)
          Transformation.new(transformation_name(transformation), keep)
        else
          raise Error.new("Transformations must be specified through values of type 'str' or 'dict', " \
                          "but a value of type '#{python_type_class(entry)}' was given")
        end
      end
    end

    private def self.transformation_name(name : String) : String
      return name if name.in?("dedup", "flatten")
      raise Error.new("Unknown transformation '#{name}'")
    end

    # Python's type() for the values a transformation entry can hold, as it
    # renders inside the rejection above ("<class 'int'>").
    private def self.python_type_class(value : JSON::Any) : String
      case value.raw
      when Nil     then "<class 'NoneType'>"
      when Bool    then "<class 'bool'>"
      when Int64   then "<class 'int'>"
      when Float64 then "<class 'float'>"
      when String  then "<class 'str'>"
      when Array   then "<class 'list'>"
      else              "<class 'dict'>"
      end
    end

    # Python's str() for the values a rejected initial_value or variable can
    # hold, so the message quotes the value the way real formats it ('0',
    # 'abc', 'True', 'None'). Nested values are str()'d as part of a container,
    # where Python quotes strings with repr().
    private def self.python_str(value : JSON::Any, nested : Bool = false) : String
      case raw = value.raw
      when Hash
        "{" + raw.map { |key, sub| "#{python_str(JSON::Any.new(key), nested: true)}: #{python_str(sub, nested: true)}" }.join(", ") + "}"
      when Array
        "[" + raw.map { |sub| python_str(sub, nested: true) }.join(", ") + "]"
      when String
        nested ? python_repr_string(raw) : raw
      when Nil  then "None"
      when Bool then raw ? "True" : "False"
      else           raw.to_s
      end
    end

    private def self.python_repr_string(text : String) : String
      if text.includes?('\'') && !text.includes?('"')
        "\"" + text.gsub('\\', "\\\\").gsub('"', "\\\"").gsub('\n', "\\n").gsub('\r', "\\r").gsub('\t', "\\t") + "\""
      else
        "'" + text.gsub('\\', "\\\\").gsub('\'', "\\'").gsub('\n', "\\n").gsub('\r', "\\r").gsub('\t', "\\t") + "'"
      end
    end

    private def self.matches?(name : String, pattern_type : String, patterns : Array(String)) : Bool
      patterns.any? do |pattern|
        case pattern_type
        when "prefix" then name.starts_with?(pattern)
        when "suffix" then name.ends_with?(pattern)
        else               name.matches?(Regex.new(pattern))
        end
      end
    end

    # The per-variable step. dict_merge=shallow swaps real's ObjectMerger for
    # a ShallowMerger, which only merges the two top-level dicts key by key -
    # the recursion below it still runs on the plain ObjectMerger, where no
    # dict strategy is registered, so a nested dict pair falls through to
    # default_merge (replace unless told otherwise).
    private def self.merge_top(merger : Merger, path : Array(String),
                               left : JSON::Any, right : JSON::Any) : JSON::Any
      if merger.options.dict_merge == "shallow" && left.as_h? && right.as_h?
        return transform(merger, merge_dicts(merger, path, left, right))
      end
      merge(merger, path, left, right)
    end

    # One merge step: real's lookup_merge_strategy picks the strategy (the
    # registered type strategies first, list then dict, then a type conflict,
    # then the default one) and every result passes back through transform.
    private def self.merge(merger : Merger, path : Array(String),
                           left : JSON::Any, right : JSON::Any) : JSON::Any
      transform(merger, apply(merger, strategy(merger, left, right), path, left, right))
    end

    private def self.strategy(merger : Merger, left : JSON::Any, right : JSON::Any) : Symbol
      options = merger.options
      return list_strategy(options.list_merge) if left.as_a? && right.as_a?
      if options.dict_merge != "shallow" && left.as_h? && right.as_h?
        return dict_strategy(options.dict_merge)
      end
      return options.type_conflict_merge == "keep" ? :keep : :replace if type_conflict?(left, right)
      options.default_merge == "keep" ? :keep : :replace
    end

    private def self.list_strategy(list_merge : String) : Symbol
      case list_merge
      when "append"  then :list_append
      when "prepend" then :list_prepend
      when "merge"   then :list_merge
      when "replace" then :replace
      else                :keep
      end
    end

    private def self.dict_strategy(dict_merge : String) : Symbol
      case dict_merge
      when "deep"    then :dict_merge
      when "replace" then :replace
      else                :keep
      end
    end

    private def self.apply(merger : Merger, strategy : Symbol, path : Array(String),
                           left : JSON::Any, right : JSON::Any) : JSON::Any
      case strategy
      when :list_append  then JSON::Any.new(left.as_a + right.as_a)
      when :list_prepend then JSON::Any.new(right.as_a + left.as_a)
      when :list_merge   then merge_indexed(merger, path, left, right)
      when :dict_merge   then merge_dicts(merger, path, left, right)
      when :replace      then right
      else                    left
      end
    end

    # Real's DictMergeStrategies.Merge: a key only one side has is copied
    # over, a shared key recurses. It appends the key to the shared path and
    # never pops it, which is why a second conflicting sibling reports the
    # first one's key too.
    private def self.merge_dicts(merger : Merger, path : Array(String),
                                 left : JSON::Any, right : JSON::Any) : JSON::Any
      merged = left.as_h.dup
      right.as_h.each do |key, sub|
        unless merged.has_key?(key)
          merged[key] = sub
          next
        end
        old_value = merged[key]
        path << key
        combined = merge(merger, path, old_value, sub)
        before_override(merger, path, old_value, combined)
        merged[key] = combined
      end
      JSON::Any.new(merged)
    end

    # Real's ListMergeStrategies.Merge (list_merge=merge): the index is the
    # key, so each element is merged against the left side's same index and
    # the rest of the right side is appended. The index goes onto the shared
    # path (again never popped), so the second conflicting index reports
    # 'pa_b.0.1'.
    private def self.merge_indexed(merger : Merger, path : Array(String),
                                   left : JSON::Any, right : JSON::Any) : JSON::Any
      result = left.as_a.dup
      right.as_a.each_with_index do |sub, index|
        if index >= result.size
          result.concat(right.as_a[index..])
          break
        end
        old_value = result[index]
        path << index.to_s
        combined = merge(merger, path, old_value, sub)
        before_override(merger, path, old_value, combined)
        result[index] = combined
      end
      JSON::Any.new(result)
    end

    # Real's ObjectMerger.transform: every declared transformation runs in
    # playbook order and only on a list result (all transformations are
    # registered for `list`). build_transformations only lets dedup and
    # flatten through, so anything else here is flatten.
    private def self.transform(merger : Merger, value : JSON::Any) : JSON::Any
      merger.transformations.each do |transformation|
        array = value.as_a?
        next unless array
        value = if transformation.name == "dedup"
                  JSON::Any.new(dedup(array, transformation.keep))
                else
                  JSON::Any.new(flatten(array))
                end
      end
      value
    end

    # Real's Dedup validates `keep` when it first runs, not when the option is
    # parsed, so a bad keep only fails a merge whose result is a list.
    private def self.dedup(value : Array(JSON::Any), keep : String) : Array(JSON::Any)
      result = [] of JSON::Any
      case keep
      when "first"
        value.each do |item|
          result << item unless result.any? { |seen| python_equal(seen, item) }
        end
      when "last"
        value.reverse_each do |item|
          result.unshift(item) unless result.any? { |seen| python_equal(seen, item) }
        end
      else
        raise Error.new("Unsupported 'keep' value for deduplication transformation. " \
                        "Given was '#{keep}', but must be either 'first' or 'last'")
      end
      result
    end

    private def self.flatten(value : Array(JSON::Any)) : Array(JSON::Any)
      result = [] of JSON::Any
      value.each do |item|
        if nested = item.as_a?
          result.concat(flatten(nested))
        else
          result << item
        end
      end
      result
    end

    # Real's before_override: a type conflict (neither value is an instance of
    # the other's type) or two different non-container values. Note the
    # old_value it is handed is the ORIGINAL left side, so replacing a dict
    # with its merged copy is not itself an override - the nested conflicts
    # that merge reported are.
    private def self.before_override(merger : Merger, path : Array(String),
                                     old_value : JSON::Any, new_value : JSON::Any) : Nil
      conflict = type_conflict?(old_value, new_value) ||
                 (!container?(new_value) && !python_equal(old_value, new_value))
      return unless conflict
      message = "The key '#{path.last}' with value '#{python_str(old_value)}' " \
                "will be overwritten with value '#{python_str(new_value)}' from '#{path.join(".")}'"
      case merger.options.override
      when "error" then raise Error.new(message)
      when "warn"  then merger.warning_sink.try &.call(message)
      end
    end

    private def self.container?(value : JSON::Any) : Bool
      value.raw.is_a?(Hash) || value.raw.is_a?(Array)
    end

    private def self.type_conflict?(old_value : JSON::Any, new_value : JSON::Any) : Bool
      !python_isinstance?(old_value, python_type(new_value)) &&
        !python_isinstance?(new_value, python_type(old_value))
    end

    private def self.python_type(value : JSON::Any) : String
      case value.raw
      when Bool    then "bool"
      when Int64   then "int"
      when Float64 then "float"
      when String  then "str"
      when Hash    then "dict"
      when Array   then "list"
      else              "none"
      end
    end

    # Python's only cross-type isinstance relation among the values a lookup
    # can return: bool is a subclass of int.
    private def self.python_isinstance?(value : JSON::Any, type_name : String) : Bool
      own = python_type(value)
      own == type_name || (type_name == "int" && own == "bool")
    end

    # Python's `!=`, which compares numbers by value (1 == 1.0 == True) and
    # containers element-wise.
    private def self.python_equal(left : JSON::Any, right : JSON::Any) : Bool
      case python_type(left)
      when "dict" then python_hash_equal(left, right)
      when "list" then python_array_equal(left, right)
      when "none" then right.raw.nil?
      when "str"  then right.raw.is_a?(String) && left.as_s == right.as_s
      when "bool", "int", "float"
        python_numeric_equal?(left, right)
      else
        left == right
      end
    end

    private def self.python_hash_equal(left : JSON::Any, right : JSON::Any) : Bool
      left_hash, right_hash = left.as_h, right.as_h?
      return false unless right_hash && left_hash.size == right_hash.size
      left_hash.all? { |key, sub| right_hash.has_key?(key) && python_equal(sub, right_hash[key]) }
    end

    private def self.python_array_equal(left : JSON::Any, right : JSON::Any) : Bool
      left_array, right_array = left.as_a, right.as_a?
      return false unless right_array && left_array.size == right_array.size
      left_array.each_with_index.all? { |sub, index| python_equal(sub, right_array[index]) }
    end

    private def self.python_numeric_equal?(left : JSON::Any, right : JSON::Any) : Bool
      case right.raw
      when Bool, Int64, Float64 then python_number(left) == python_number(right)
      else                           false
      end
    end

    private def self.python_number(value : JSON::Any) : Float64
      case raw = value.raw
      when Bool    then raw ? 1.0 : 0.0
      when Int64   then raw.to_f
      when Float64 then raw
      else              0.0
      end
    end
  end
end
