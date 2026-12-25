require "yaml"
require "./var_origin"

module Krikri
  # Registry of UNSAFE TEXTS - strings that are verbatim content, never
  # template text, wherever they surface. Two sources feed it:
  #
  # - YAML `!unsafe`-tagged scalars (Ansible's `!unsafe` tag: "this
  #   value is never templated"). Parsed YAML loses tag information by
  #   the time it becomes JSON::Any, so each YAML var source (playbook,
  #   role defaults/vars, vars_files, include_vars, inventory host/group
  #   vars, extra-vars) pre-scans its raw text with #mark_yaml_text
  #   before parsing, and every scalar carrying the `!unsafe` tag is
  #   recorded here by its exact text.
  # - execution results: every string inside a `register:`ed module
  #   result, a `set_fact:` write, or a gathered fact that contains Jinja
  #   markers is recorded (TaskExecutor#build_vars_context walks the
  #   per-host stores once per task before publishing the unsafe-name
  #   registry). This is the value-level complement to the name registry:
  #   the name gate stops a DIRECT reference (`{{ r.stdout }}`) from
  #   re-rendering, while the text set also stops the same hostile text
  #   after it flowed through an author-defined template or a set_fact
  #   copy - ansible-core's taint follows the data, and a hostile
  #   target must not get controller code execution by returning stdout
  #   shaped like `{{ lookup('pipe', ...) }}` no matter how many author
  #   templates relay it.
  #
  # The re-render gates consult #unsafe_for? alongside the per-host
  # unsafe-name registry: a registered value is passed through verbatim on
  # every evaluation path. ansible-core taints the ONE object its `!unsafe`
  # constructor built and consults that object's tag everywhere
  # (`_internal/_yaml/_constructor.py:200-206`). krikri's values carry no
  # tag, so the text is the taint wherever it surfaces (#2971); only a
  # binding the author declared with the same text untagged is exempt,
  # recorded as the mapping keys along its path (#2918: `raw: !unsafe
  # "{{ x }}"` beside an untagged `plain: "{{ x }}"` leaves `plain`
  # renderable). Execution-resolved content has no such exemption.
  #
  # The registry is closed under DERIVATION: every render whose output
  # was demonstrably fed by a registered/execution-resolved string is
  # itself recorded (#mark_unsafe at the span gate, #mark_derived for
  # whole-text concatenation), so the set tracks ansible-core's
  # taint-follows-the-data type across transforms that change the text
  # (`| trim`, `| lower`) and through author templates that relay it.
  module UnsafeValues
    @@texts = Set(String).new

    # Hostile texts that came from execution DATA rather than an author's
    # `!unsafe` tag: module results, facts, set_fact writes and every
    # render derived from them (#mark_value/#mark_unsafe/#mark_derived).
    # The text is the taint itself, so a gate holding no variable name in
    # hand keeps treating it as verbatim.
    @@execution_texts = Set(String).new

    # Each `!unsafe` scalar's text -> the mapping keys on its path in the
    # document it came from (the top-level key of a vars file is the
    # variable name; a play's `vars:` block or a YAML inventory's
    # group/host `vars:` nest it deeper). A text with no entry could not
    # be bound to any name and keeps the pre-existing text-only verdict.
    @@tagged_owners = Hash(String, Set(String)).new

    # The same trail for each UNTAGGED scalar holding a Jinja marker, the
    # only bindings #unsafe_for? lets a tagged text render under.
    @@trusted_owners = Hash(String, Set(String)).new

    # Declaration sites of tagged and untagged YAML scalars, keyed by
    # "expanded path:line:column" and holding the scalar's own text. A
    # binding whose origin is one of these is answered by its OWN
    # declaration, not by another declaration that happens to spell the
    # same text under the same variable name in a different task/file
    # scope (the cross-scope twin case).
    @@tagged_sites = Hash(String, String).new
    @@trusted_sites = Hash(String, String).new

    # Rendered template OUTPUT that still carries Jinja markers: final data
    # that must never be re-scanned as a fresh template source even when it
    # was computed from ordinary, trusted variables (e.g. two safe halves
    # concatenated into `{{ lookup(...) }}`). Kept separate from @@texts so
    # an author template spelling the same text still renders under its own
    # declaration (see #unsafe_for?); execution-derived output still rides
    # @@texts/@@execution_texts through #mark_unsafe.
    @@derived_texts = Set(String).new

    # The native YAML type of each tagged scalar, by its text. The
    # `!unsafe` tag suppresses TEMPLATING, never the scalar's implicit
    # type: ansible-core's construct_yaml_unsafe re-resolves the node's
    # implicit tag and constructs the resulting type before tainting it
    # (`_internal/_yaml/_constructor.py:152-206`), so `!unsafe "true"` is a
    # bool and `!unsafe "1"` an int - live-verified vs 2.21.6 (`type_debug`
    # says `bool int`, `b | int` is 1, `b | string` is `True`, `b | to_json`
    # is `true`). Only non-string resolutions are stored: every other
    # scalar already IS its own text, and text-keyed storage inherits the
    # same value-identity limitation as @@texts (issue #2918).
    @@native_types = Hash(String, JSON::Any).new

    # Conditional clause texts, as {keyword, text}, split by whether the
    # scalar carried `!unsafe`. The refusal only gets the clause's text, so
    # a text the author also wrote untagged is left to evaluate: refusing
    # it would fail a trusted `when:` because of an unrelated task.
    CONDITIONAL_KEYS = {"when", "changed_when", "failed_when", "until", "that"}
    @@tagged_clauses = Set({String, String}).new
    @@trusted_clauses = Set({String, String}).new

    # Type-like texts that some document spells as an ordinary QUOTED
    # string (`plain: "true"` next to `raw: !unsafe "true"`). ansible keeps
    # the hand-written string a string and types only the tagged value, a
    # distinction this text-keyed registry cannot make (issue #2918), so an
    # ambiguous text is left alone rather than silently retyping the
    # author's own string - the pre-typing behavior, never a new
    # divergence.
    @@quoted_texts = Set(String).new

    # Scans *text* (a YAML document about to be parsed) for `!unsafe`
    # -tagged scalars and records their values. Cheap when the document
    # contains no tag at all; a malformed document must never fail the
    # real parse that follows, so any pull-parser error is swallowed.
    # A parseABLE document whose walk still fails (any non-parse
    # exception mid-walk) must neither crash the run nor silently
    # disable marking: the walk degrades to a partial pass (scalars
    # recorded before the failure stay registered - the registry only
    # grows) and the abort is surfaced as a warning, because an
    # unmarked `!unsafe` scalar is a silently disabled security control.
    def self.mark_yaml_text(text : String, path : String? = nil) : Nil
      return unless text.includes?("!unsafe") || text.includes?("{{") || text.includes?("{%") || text.includes?("{#")
      begin
        YAML::PullParser.new(text) do |parser|
          parser.read_stream do
            parser.read_document do
              walk(parser, [] of String, path)
            end
          end
        end
      rescue YAML::ParseException
        nil
      rescue ex : Exception
        STDERR.puts "[WARNING]: !unsafe pre-scan aborted mid-document (#{ex.class}: #{ex.message}); any !unsafe scalars after the failure point were NOT marked and will be treated as template text. Document began with: #{text.byte_slice(0, 120)}"
      end
    end

    # Whether *raw* is the exact text of a `!unsafe`-tagged scalar or of
    # a string inside an execution result (module result / fact /
    # set_fact) that contains Jinja markers.
    def self.unsafe_text?(raw : String) : Bool
      @@texts.includes?(raw)
    end

    # Whether a value with the exact text *raw*, read as the value of the
    # variable *name*, is verbatim content. ansible-core's taint travels
    # with the value into every name it is copied to (a loop's `item`, an
    # include's vars:, a lookup('vars') result - #2971), so a tagged text is
    # verbatim under any name. The one exception is a name the author
    # declared with that same text UNTAGGED and never tagged: that binding
    # holds its own template and renders exactly once (issue #2918).
    def self.unsafe_for?(name : String?, raw : String, site : String? = nil) : Bool
      derived = @@derived_texts.includes?(raw)
      return false unless @@texts.includes?(raw) || derived
      if site && !(verdict = site_verdict(site, raw)).nil?
        return verdict
      end
      if @@execution_texts.includes?(raw)
        return !trusted_name_owner?(name, raw)
      end
      return true if name.nil? || name.empty?
      tagged = @@tagged_owners[raw]?
      if derived && tagged.nil? && !@@texts.includes?(raw)
        return !trusted_name_owner?(name, raw)
      end
      unsafe_for_owners?(name, raw, tagged)
    end

    # The verdict a scalar's own YAML declaration site gives for *raw*, or
    # nil when *site* is not a scalar declaration or declares different text.
    private def self.site_verdict(site : String, raw : String) : Bool?
      if (tagged_text = @@tagged_sites[site]?) && tagged_text == raw
        true
      elsif (trusted_text = @@trusted_sites[site]?) && trusted_text == raw
        false
      end
    end

    private def self.trusted_name_owner?(name : String?, raw : String) : Bool
      return false unless name
      @@trusted_owners[raw]?.try(&.includes?(name)) || false
    end

    private def self.unsafe_for_owners?(name : String, raw : String, tagged : Set(String)?) : Bool
      # Text with no Jinja marker cannot inject anything; all the verdict
      # drives there is the conditional refusal, which stays with the
      # binding the author tagged (issue #2967).
      return !tagged || tagged.includes?(name) unless marked?(raw)
      return true unless trusted_name_owner?(name, raw)
      !!tagged.try(&.includes?(name))
    end

    # #unsafe_text? for a gate that is about to EVALUATE a stored value and
    # has no variable name in hand: a text the author also declared untagged
    # may be that trusted declaration being read (issue #2918), so it is left
    # to the name-aware gates.
    def self.verbatim?(raw : String) : Bool
      return false unless @@texts.includes?(raw) || @@derived_texts.includes?(raw)
      !@@trusted_owners.has_key?(raw)
    end

    # Whether *raw* is final rendered output (see @@derived_texts) rather
    # than author template source.
    def self.rendered_output?(raw : String) : Bool
      @@derived_texts.includes?(raw)
    end

    # Whether *raw* is tainted data for a value-context gate: an author
    # !unsafe/execution text OR final rendered output, unless the author
    # declared the same text untagged under this exact binding.
    def self.value_verbatim?(name : String?, raw : String, site : String? = nil) : Bool
      unsafe_for?(name, raw, site)
    end

    # Canonical declaration-site key shared with FileVarOrigin#site_key.
    def self.site_key(path : String?, line : Int32, column : Int32) : String?
      return nil unless path
      return nil if line <= 0 || column <= 0
      "#{File.expand_path(path)}:#{line}:#{column}"
    end

    def self.site_key_for_origin(origin : VarOrigin?) : String?
      origin.is_a?(FileVarOrigin) ? origin.site_key : nil
    end

    # Whether *raw* was written as the value of the keyword *key* (such as
    # "when" or "changed_when") as a `!unsafe`-tagged STRING scalar.
    # ansible-core's templating trust check refuses to evaluate such a
    # scalar, while a tagged non-string (`!unsafe "true"`/`"1"`) constructs
    # its native type first and takes the ordinary bool/non-string paths
    # (issue #2949).
    def self.tagged_string_under?(key : String, raw : String) : Bool
      return false if @@native_types.has_key?(raw)
      clause = {key, raw}
      @@tagged_clauses.includes?(clause) && !@@trusted_clauses.includes?(clause)
    end

    # The value ansible-core holds for a variable whose stored text is
    # *raw*, when that text was a `!unsafe` scalar of a non-string YAML
    # type - nil for every string-typed or untagged text.
    def self.native_value?(raw : String) : JSON::Any?
      return nil if @@quoted_texts.includes?(raw)
      @@native_types[raw]?
    end

    # *value* with its `!unsafe` scalar's native YAML type restored (a
    # string whose exact text is a registered tagged bool/int/float/null
    # becomes that value), or *value* unchanged.
    def self.with_native_type(value : JSON::Any) : JSON::Any
      raw = value.raw
      return value unless raw.is_a?(String)
      native_value?(raw) || value
    end

    # Binds every `!unsafe` text inside *value* to *name* as well. A vars
    # file loaded with include_vars's `name:` option is wrapped under a new
    # root (`os_vars`), so the variable that now holds a tagged scalar is
    # no longer any key its document spelled - without this its text would
    # lose its binding and be re-rendered as template source.
    def self.alias_binding(name : String, value : JSON::Any) : Nil
      case raw = value.raw
      when String
        return unless (owners = @@tagged_owners[raw]?)
        owners.add(name)
      when Array
        raw.each { |element| alias_binding(name, element) }
      when Hash
        raw.each_value { |element| alias_binding(name, element) }
      end
    end

    # Whether *text* embeds any registered hostile text as a substring -
    # the read-only twin of #mark_derived's own scan. The exact-text
    # registry holds the LEAF strings of an execution result, so a
    # container's stringified form (`["{{ ... }}"]`, `{"k": "{{ ... }}"}`)
    # is a member nowhere, yet every hostile leaf it carries appears in it
    # verbatim - a re-render decision on that text must treat it as
    # tainted exactly like ansible-core's taint-follows-the-data
    # model, or the hostile leaves inside the container get rendered as
    # controller-side template text (a task-level `vars: b: "{{ r.stdout_
    # lines }}"` re-rendered the whole-list repr and executed a
    # `lookup('pipe', ...)` the module result merely carried as data).
    # Same cost model as #mark_derived: only called on text that still
    # contains a Jinja marker.
    def self.contains_unsafe?(text : String) : Bool
      return false unless text.includes?("{{") || text.includes?("{%") || text.includes?("{#")
      @@texts.any? { |hostile| text.includes?(hostile) }
    end

    # Records *text* as hostile with no substring scan - the DERIVATION
    # closure of the registry. Callers invoke it exactly where an
    # evaluation path has just established that a render's OUTPUT was fed
    # by execution-resolved data (the span gate saw a resolved root in the
    # expression, a registered hostile inside the output, or a resolved
    # hostvars origin). ansible-core types that output
    # AnsibleUnsafeText and every later decision honors the type; krikri
    # has no string type to piggyback on, so the derivation is recorded
    # here the moment it happens - otherwise a transform that alters the
    # registered text (`| trim`, `| lower`, concatenation relayed through
    # an author variable) produced a string that neither the name gate
    # (the flattened value surfaces under no resolved name) nor the
    # substring scan (the text no longer contains any registered leaf)
    # could recognise, and it was re-rendered as template text.
    # Same cost model as the rest of the registry: only brace-bearing
    # output is ever stored.
    def self.mark_unsafe(text : String) : Nil
      return unless text.includes?("{{") || text.includes?("{%") || text.includes?("{#")
      @@texts.add(text)
      @@execution_texts.add(text)
    end

    # #mark_unsafe for the output of *expression*. An output the expression
    # spells out as a literal is the author's text, not relayed data, and a
    # text already registered is verbatim as it stands: promoting either to
    # execution data would stop every other variable holding it from
    # rendering (#2964, #2918).
    def self.mark_unsafe_output(text : String, expression : String) : Nil
      mark_unsafe(text) unless @@texts.includes?(text) || expression.includes?(text)
    end

    # Records every brace-bearing string inside an execution result
    # (*value*) - called on the per-host registered/set_fact/fact stores
    # once per task. Only strings that actually contain a Jinja marker
    # are recorded, so the common case (plain command output, ordinary
    # facts) adds nothing and costs one `includes?` per string.
    def self.mark_value(value : JSON::Any) : Nil
      case raw = value.raw
      when String
        # Already-recorded text: re-adding to both sets is a no-op, and
        # `build_vars_context` sweeps the same stores once per task, so
        # skip the set inserts for text already known hostile
        # (issue #3299). The scan below stays the gate for new text.
        return if @@execution_texts.includes?(raw)
        if raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")
          @@texts.add(raw)
          @@execution_texts.add(raw)
        end
      when Array
        raw.each { |element| mark_value(element) }
      when Hash
        raw.each_value { |element| mark_value(element) }
      end
    end

    # Records *text* when it is a DERIVED string - a render whose output
    # embedded a registered hostile text (an author template like
    # `loop: ["{{ r.stdout }}-suffix"]` pulls the hostile result value in
    # as data; the concatenated output is itself unsafe exactly like
    # ansible-core's taint-follows-the-data model). The exact-text
    # registry alone cannot see the derived string, so without this the
    # hostile braces embedded in it would be re-rendered as template text
    # the next time the value surfaces (e.g. `msg: "{{ item }}"` over the
    # derived loop item). Substring match against the registry: any
    # output containing a registered hostile text was necessarily fed by
    # it (or coincides with it, which is the same verdict). Cheap: the
    # scan only runs when the output still contains a Jinja marker, which
    # after a normal render means hostile content survived in it.
    # Records rendered template OUTPUT carrying Jinja markers as final,
    # inert data (see @@derived_texts). Only brace-bearing output is stored:
    # ordinary rendered text can never be re-scanned as a template anyway.
    def self.mark_rendered_output(text : String) : Nil
      return unless text.includes?("{{") || text.includes?("{%") || text.includes?("{#")
      return if @@execution_texts.includes?(text)
      @@derived_texts.add(text)
    end

    # Records every brace-bearing string leaf inside *value* as final
    # rendered output.
    def self.mark_rendered_value(value : JSON::Any) : Nil
      case raw = value.raw
      when String
        mark_rendered_output(raw)
      when Array
        raw.each { |element| mark_rendered_value(element) }
      when Hash
        raw.each_value { |element| mark_rendered_value(element) }
      end
    end

    def self.mark_derived(text : String) : Nil
      return unless text.includes?("{{") || text.includes?("{%") || text.includes?("{#")
      derived = false
      @@texts.each do |hostile|
        next if hostile == text
        if text.includes?(hostile)
          derived = true
          break
        end
      end
      if derived
        @@texts.add(text)
        @@execution_texts.add(text)
      end
    end

    # A scalar's text resolved the way ansible-core's unsafe constructor
    # does (implicit YAML resolution, ignoring the scalar's quoting
    # style), or nil when it resolves to a string. Timestamps stay
    # strings: krikri carries a plain timestamp as text too, so typing
    # only the tagged spelling would be the divergence.
    private def self.implicit_type(value : String) : JSON::Any?
      case resolved = YAML::Schema::Core.parse_scalar(value)
      when Bool
        JSON::Any.new(resolved)
      when Int64
        JSON::Any.new(resolved)
      when Float64
        JSON::Any.new(resolved)
      when Nil
        JSON::Any.new(nil)
      end
    end

    private def self.register_native_type(value : String) : Nil
      if typed = implicit_type(value)
        @@native_types[value] = typed
      end
    end

    private def self.note_quoted_scalar(value : String) : Nil
      @@quoted_texts.add(value) if implicit_type(value)
    end

    # Reads the one node starting at the parser's current kind. *keys* is
    # the mapping-key trail that reached it, the bindings a tagged scalar
    # can be read through (#register_tagged).
    private def self.walk(parser : YAML::PullParser, keys : Array(String), path : String? = nil) : Nil
      case parser.kind
      when .scalar?
        tag = parser.tag
        quoted = !parser.scalar_style.plain?
        line, column = parser.location
        value = parser.read_scalar
        site = site_key(path, line, column)
        if tag == "!unsafe"
          @@texts.add(value)
          @@tagged_sites[site] = value if site
          register_native_type(value)
          register_tagged(value, keys)
          register_clause(@@tagged_clauses, value, keys)
          return
        end
        @@trusted_sites[site] = value if site
        register_clause(@@trusted_clauses, value, keys)
        register_owners(@@trusted_owners, value, keys) if marked?(value)
        if quoted && (tag.nil? || tag == "tag:yaml.org,2002:str")
          note_quoted_scalar(value)
        end
      when .sequence_start?
        parser.read_sequence_start
        walk_sequence(parser, keys, path)
      when .mapping_start?
        parser.read_mapping_start
        walk_mapping(parser, keys, path)
      when .alias?
        parser.read_alias
      end
    end

    # A mapping pairs each key with the value after it, so the key joins
    # the trail of every value below it - a nested `vars:` block adds its
    # outer keys (`all`, `children`, a group name) beside the variable
    # name, and a match on any of them is the binding's own name.
    private def self.walk_mapping(parser : YAML::PullParser, keys : Array(String), path : String? = nil) : Nil
      loop do
        case parser.kind
        when .mapping_end?
          parser.read_next
          return
        when .scalar?
          key = parser.read_scalar
          walk(parser, keys + [key], path)
        when .mapping_start?, .sequence_start?, .alias?
          # A complex key (`? [a, b]`) names no binding; still read both
          # nodes so a tag inside them is recorded (text-keyed).
          walk(parser, keys, path)
          walk(parser, keys, path)
        else
          return
        end
      end
    end

    private def self.walk_sequence(parser : YAML::PullParser, keys : Array(String), path : String? = nil) : Nil
      loop do
        case parser.kind
        when .sequence_end?
          parser.read_next
          return
        when .mapping_end?, .stream_end?, .document_end?
          return
        else
          walk(parser, keys, path)
        end
      end
    end

    private def self.register_clause(clauses : Set({String, String}), value : String, keys : Array(String)) : Nil
      return unless (key = keys.last?) && CONDITIONAL_KEYS.includes?(key)
      clauses << {key, value}
    end

    private def self.register_owners(registry : Hash(String, Set(String)), value : String, keys : Array(String)) : Nil
      return if keys.empty?
      owners = registry[value] ||= Set(String).new
      keys.each { |key| owners.add(key) }
    end

    private def self.register_tagged(value : String, keys : Array(String)) : Nil
      register_owners(@@tagged_owners, value, keys)
    end

    private def self.marked?(text : String) : Bool
      text.includes?("{{") || text.includes?("{%") || text.includes?("{#")
    end
  end
end
