# Shared between the executor/validator (variable_substitutor.cr,
# argspec_validator.cr) and the plugin-side BasePlugin param parsing, which
# compile into DIFFERENT binaries (krikri-playbook vs each bin/plugins/*
# binary) and share no other file that both already require - so this file
# is the one place both sides can require without dragging the whole
# substitutor (the Jinja engine and all) into every plugin binary or
# base_plugin into the main executable.
#
# It began as just the omit sentinel shim and now carries the wire
# sentinels/markers and their user-text escaping, Python value semantics
# (int, bool, timedelta, float repr, datetime/date), non-string literal
# markers, Python type-name reporting, bigint/key markers, and the
# argspec/action failure wording both binaries must agree on.
require "base64"
require "./python_yaml_time"

module Krikri
  # Sentinel a rendered param value is compared against to detect
  # Ansible's `omit` magic variable (`{{ item.proto | default(omit) }}`).
  # Ansible's `omit` causes the *parameter itself* to be dropped from
  # the module call entirely, not set to some placeholder value - can't be
  # represented as a plain rendered string, so FilterEngine's `default`
  # resolves a bare `omit` argument to this unique marker instead, and
  # #substitute_task_params (the one place that assembles a task's final
  # param hash) strips any key whose fully-substituted value equals it.
  #
  # Lives here rather than beside the substitutor because it also rides the
  # controller-side python plugin wire: PythonFilterRunner ships it in its
  # wrapper request so a custom filter's `omit` argument can become the
  # object ansible-core 2.19+ passes (`_OmitType`, including 2.21.6;
  # issue #2282), and that runner is a leaf file the substitutor itself
  # requires.
  OMIT_SENTINEL = "\u{E000}omit:"

  # The null/None counterpart to OMIT_SENTINEL (above).
  # The param wire between the executor and a plugin binary is
  # strings-only, so a module call whose param natively resolved to
  # Python None (`enablerepo: "{{ item.enablerepo | default('') }}"` with
  # a null item field) would collapse to the
  # same "" as a real empty string, which Ansible's argument specs
  # treat completely differently: an explicit None raises in
  # check_type_list, while an empty string splits to [''], a real
  # one-element list rather than an empty list (ansible-core 2.21.6;
  # issue #3635). The executor marks such
  # params with this sentinel, BasePlugin demotes it back to "" (plus a
  # null bookkeeping entry) so every plugin that never asks about it
  # stays behavior-identical, and only plugins that mirror a real
  # module's argspec consult BasePlugin#explicit_null_param?.
  NONE_SENTINEL = "\u{E000}none:"

  # --- User-text wire escaping (issue #3622) -----------------------------
  #
  # Every in-band wire marker in this file uses the private-use character
  # U+E000 (and U+E001/U+E002 as payload separators). User-authored text
  # can contain those characters too, so before user data enters a marker-
  # bearing wire it is escaped: each U+E000/U+E001/U+E002/NUL becomes a
  # fixed three-character escape token. Escape tokens are disjoint from
  # every marker prefix (they are the pair U+E000 U+E000 followed by an
  # ASCII tag), and are restored to the original bytes only at the final
  # decoding boundary (plugin demotion, display, file/module output).
  #
  # The two plain-ASCII sentinels were moved into this same namespace so a
  # literal string equal to the old __crystal_ansible_omit__/none text can
  # no longer collide with them at all.
  USER_ESCAPE_E000 = "\u{E000}\u{E000}0"
  USER_ESCAPE_E001 = "\u{E000}\u{E000}1"
  USER_ESCAPE_E002 = "\u{E000}\u{E000}2"
  USER_ESCAPE_NUL  = "\u{E000}\u{E000}N"

  # Plugin-internal marker prefixes. A plugin process writes these into its
  # result JSON (its own engine-generated bigint/nonfinite values); the
  # controller's BigJson parser translates them to the single-U+E000 wire
  # markers AFTER escaping every raw user string, so a module returning the
  # literal text "\uE000bigint:123" is never rewritten.
  PLUGIN_BIGINT_SENTINEL_PREFIX = "\u{E000}\u{E001}bigint:"
  PLUGIN_NONFINITE_FLOAT_PREFIX = "\u{E000}\u{E001}nonfinite:"

  def self.plugin_bigint_sentinel(digits : String) : String
    PLUGIN_BIGINT_SENTINEL_PREFIX + digits
  end

  # YAML/TOML parsers hand unquoted wide integers back as a marker string
  # (yaml_bigint.cr / toml_parser.cr). While a user document is being
  # parsed through YamlUserData, they emit this intermediate prefix so
  # escape_tree can distinguish a genuine wide-int literal from a user
  # quoted string that merely spells the bigint sentinel; escape_tree
  # converts it to BIGINT_SENTINEL_PREFIX after escaping user strings.
  YAML_BIGINT_SENTINEL_PREFIX = "\u{E000}\u{E001}yamlbigint:"

  @@yaml_marker_fibers = Hash(UInt64, Int32).new
  @@yaml_marker_mutex = Mutex.new

  def self.with_yaml_bigint_marker(&)
    fiber_id = Fiber.current.object_id
    @@yaml_marker_mutex.synchronize { @@yaml_marker_fibers[fiber_id] = (@@yaml_marker_fibers[fiber_id]? || 0) + 1 }
    begin
      yield
    ensure
      @@yaml_marker_mutex.synchronize do
        count = (@@yaml_marker_fibers[fiber_id]? || 1) - 1
        if count <= 0
          @@yaml_marker_fibers.delete(fiber_id)
        else
          @@yaml_marker_fibers[fiber_id] = count
        end
      end
    end
  end

  def self.yaml_bigint_marker_active? : Bool
    fiber_id = Fiber.current.object_id
    @@yaml_marker_mutex.synchronize { @@yaml_marker_fibers.has_key?(fiber_id) }
  end

  def self.yaml_bigint_marker(digits : String) : String
    if yaml_bigint_marker_active?
      YAML_BIGINT_SENTINEL_PREFIX + digits
    else
      bigint_sentinel(digits)
    end
  end

  # Escapes every marker-namespace character in user-origin text. Only
  # strings that actually contain one of those characters change.
  def self.escape_user_markers(text : String) : String
    return text unless text.includes?('\u{E000}') || text.includes?('\u{E001}') ||
                       text.includes?('\u{E002}') || text.includes?('\u{0}')
    String.build(text.size) do |io|
      text.each_char do |char|
        case char
        when '\u{E000}' then io << USER_ESCAPE_E000
        when '\u{E001}' then io << USER_ESCAPE_E001
        when '\u{E002}' then io << USER_ESCAPE_E002
        when '\u{0}'    then io << USER_ESCAPE_NUL
        else                 io << char
        end
      end
    end
  end

  # Escapes newly decoded marker characters in a string-literal result
  # while preserving tokens that were already escaped on the template wire
  # (a literal escape such as "\uE000" inside an expression resolves to a
  # real marker character here, not through the YAML escape pass).
  def self.escape_decoded_user_text(text : String) : String
    return text unless text.includes?('\u{E000}') || text.includes?('\u{E001}') ||
                       text.includes?('\u{E002}') || text.includes?('\u{0}')
    chars = text.chars
    String.build(text.size) do |io|
      i = 0
      size = chars.size
      while i < size
        if wire_escape_token_at?(chars, i)
          io << chars[i] << chars[i + 1] << chars[i + 2]
          i += 3
          next
        end
        case ch = chars[i]
        when '\u{E000}' then io << USER_ESCAPE_E000
        when '\u{E001}' then io << USER_ESCAPE_E001
        when '\u{E002}' then io << USER_ESCAPE_E002
        when '\u{0}'    then io << USER_ESCAPE_NUL
        else                 io << ch
        end
        i += 1
      end
    end
  end

  private def self.wire_escape_token_at?(chars : Array(Char), i : Int32) : Bool
    i + 2 < chars.size && chars[i] == '\u{E000}' && chars[i + 1] == '\u{E000}' &&
      chars[i + 2].in?('0', '1', '2', 'N')
  end

  # Restores escape tokens to their original characters. Applied once at
  # the final wire/display boundary; user text that literally contained an
  # escape-token spelling was itself escaped on entry, so one pass is
  # exact.
  def self.unescape_user_markers(text : String) : String
    return text unless text.includes?("\u{E000}\u{E000}")
    chars = text.chars
    String.build(text.size) do |io|
      i = 0
      size = chars.size
      while i < size
        if i + 2 < size && chars[i] == '\u{E000}' && chars[i + 1] == '\u{E000}'
          case chars[i + 2]
          when '0'
            io << '\u{E000}'
            i += 3
            next
          when '1'
            io << '\u{E001}'
            i += 3
            next
          when '2'
            io << '\u{E002}'
            i += 3
            next
          when 'N'
            io << '\u{0}'
            i += 3
            next
          end
        end
        io << chars[i]
        i += 1
      end
    end
  end

  # Recursively escapes user text in a JSON tree (values and object keys)
  # for an external input boundary that produces JSON directly rather than
  # through the YAML loader (INI inventory values, TOML documents, ...).
  def self.escape_user_markers_json(value : JSON::Any) : JSON::Any
    case raw = value.raw
    when String
      JSON::Any.new(escape_user_markers(raw))
    when Array
      JSON::Any.new(raw.map { |item| escape_user_markers_json(item) })
    when Hash
      h = Hash(String, JSON::Any).new(initial_capacity: raw.size)
      raw.each { |k, v| h[escape_user_markers(k)] = escape_user_markers_json(v) }
      JSON::Any.new(h)
    else
      value
    end
  end

  # Source-text spellings of a key that YAML/Python would have escaped
  # (\uXXXX lowercase and uppercase) for origin line scans.
  def self.yaml_escape_source_forms(text : String) : Array(String)
    lower = String.build do |io|
      text.each_char do |char|
        if char.ord > 0x7e
          if char.ord <= 0xffff
            io << "\\u" << char.ord.to_s(16).rjust(4, '0')
          else
            io << "\\U" << char.ord.to_s(16).rjust(8, '0')
          end
        else
          io << char
        end
      end
    end
    upper = String.build do |io|
      text.each_char do |char|
        if char.ord > 0x7e
          if char.ord <= 0xffff
            io << "\\u" << char.ord.to_s(16).upcase.rjust(4, '0')
          else
            io << "\\U" << char.ord.to_s(16).upcase.rjust(8, '0')
          end
        else
          io << char
        end
      end
    end
    forms = [] of String
    forms << lower if lower != text
    forms << upper if upper != text && upper != lower
    forms
  end

  # Recursively unescapes user text in a JSON tree (values and object keys)
  # for a display/plugin boundary. Returns a new tree; the input is not
  # mutated.
  def self.unescape_user_markers_json(value : JSON::Any) : JSON::Any
    case raw = value.raw
    when String
      JSON::Any.new(unescape_user_markers(raw))
    when Array
      JSON::Any.new(raw.map { |item| unescape_user_markers_json(item) })
    when Hash
      h = Hash(String, JSON::Any).new(initial_capacity: raw.size)
      raw.each { |k, v| h[unescape_user_markers(k)] = unescape_user_markers_json(v) }
      JSON::Any.new(h)
    else
      value
    end
  end

  # Prefix marking a param value as the JSON encoding of the
  # expression's NATIVELY-TYPED result, not substituted display text
  # (set_fact values and debug's msg-container leaves ride it).
  # The executor's param wire is strings-only, so a whole-single-span
  # `{{ expr }}` set_fact value (the only shape ansible-core's native
  # typing, 2.19 through 2.21.6, keeps unstringified) would otherwise
  # arrive at the set_fact plugin as bare text and get re-coerced by
  # string shape - which is pre-2.19 `ANSIBLE_JINJA2_NATIVE=off`
  # literal_eval behavior, not the 2.19+ rule (still current in 2.21.6)
  # that the expression's own type is the value's type: a
  # Jinja string expression stays a str even when it looks like a number,
  # so string-shape coercion turning `{{ '8.9' }}` into the float 8.9
  # makes a later str-to-str version comparison never match. The control
  # character namespaces the wire, and user values containing it are
  # escaped at ingress (issue #3622), so a *literal* (non-templated)
  # set_fact value - which still takes the legacy string-shape coercion
  # below - cannot be mistaken for the marker.
  NATIVE_TYPED_PREFIX = "\u{E000}native:"

  # Prefix marking a module-arg value as a NON-STRING YAML scalar literal -
  # an int, float or bool the playbook wrote unquoted (`copy: dest: 89`,
  # `fetch: src: true`, `debug: msg: 1.5`-style). Task#params is a
  # strings-only wire (Hash(String, String)), so stringify_value erases the
  # YAML type at parse time - and with it every behavior that hinges on the
  # value's Python type rather than its text: ansible-core 2.19+ (still
  # current in 2.21.6) passes
  # the literal AS ITS NATIVE TYPE into the action plugin, so a non-string
  # dest/src crashes Ansible's copy with "'_AnsibleTaggedInt' object has no
  # attribute 'startswith'" (bools print as plain 'bool' - they are not
  # tagged), fails fetch's action with "Invalid type supplied for dest
  # option, it must be a string", renders through template as Python
  # str(True) = "True" (not YAML's "true"), and makes falsy scalars (false,
  # 0, 0.0) count as "not provided" in copy's truthiness checks
  # (live-verified against 2.19.11 and confirmed in ansible-core 2.21.6's
  # copy/fetch/template action plugins). The parser prefixes such a literal
  # with this control character
  # plus the JSON encoding of the parsed YAML value; BasePlugin strips it
  # back to the exact same plain string every plugin saw before (so no
  # plugin that never asks changes behavior) and records the native value
  # for the plugins that mirror Ansible's type-checking - query it with
  # BasePlugin#non_string_param. Like NATIVE_TYPED_PREFIX, the leading
  # private-use control character namespaces this wire, and user values
  # containing it are escaped at ingress (issue #3622), so real user data
  # cannot be mistaken for the marker.
  #
  # The marker's other producer is the executor, for a WHOLE-SPAN template
  # (`name: "{{ 42 }}"`, `anchors: "{{ an_int_var }}"`): ansible-core's
  # templar keeps a whole-span `{{ expr }}`'s own type, so a non-string
  # result reaches the action plugin and the module as that value exactly
  # like a literal does, and a param family that only ever saw rendered
  # TEXT could not reproduce real's type errors (issue #2674). The payload
  # is again the JSON of the native value, and the demotion again yields
  # the text the wire carried before it - except where the option's
  # argument spec runs check_type_str (str/path), which the executor
  # applies itself so the param arrives as Python's str() (see
  # TaskExecutor#whole_span_native_param_wire).
  NON_STRING_PARAM_PREFIX = "\u{E000}nonstring:"

  # Prefix marking a param value as a quoted YAML STRING whose text would
  # otherwise be misread as a native/JSON shape by the argspec validator
  # (a quoted "true"/"false" or a quoted JSON object/array like "[1,2]").
  # The parser marks unquoted natives through NON_STRING_PARAM_PREFIX, so
  # an unmarked plain text used to be indistinguishable from a native one;
  # this marker restores the quoted-string type for validation while every
  # consumer demotes it back to the exact same plain string.
  QUOTED_STRING_PARAM_PREFIX = "\u{E000}quoted:"

  # The MEMBER counterpart: the parser's comma-joined list branch marks a
  # non-string scalar list member with THIS prefix instead, so a
  # single-element list whose only member is a non-string (`parents: [7]`)
  # stays distinguishable from the whole-value scalar literal (`parents:
  # 7`) that Ansible crashes on DIFFERENTLY ("object is not iterable"
  # vs "object has no attribute 'replace'"). The demotion sites treat both
  # prefixes identically - decode the JSON payload, emit the exact
  # stringify_value text - so no plugin that never asks changes behavior;
  # only the executor-side hooks mirroring Ansible's member-iterating action
  # plugins (group_by/add_host) tell them apart.
  NON_STRING_MEMBER_PREFIX = "\u{E000}nonmember:"

  # Prefix marking a host date/datetime inside the native-typed param
  # wire (issue #3628). JSON::Any cannot carry a host datetime, so its
  # typed value rides as this marker string holding the isoformat,
  # Python str() and repr() texts; action-plugin pre-checks that read a
  # str/path arg before its argspec runs see the tagged type real sees.
  DATETIME_WIRE_PREFIX = "\u{E000}datetime:"

  # Prefix marking a non-empty flat scalar list literal as the lossless
  # JSON array of its members (issue #3623). The old comma-joined wire could
  # not carry a string member containing a comma and let string members
  # looking like ints/bools/JSON be re-inferred, while an all-string list
  # was indistinguishable from a plain comma-containing string. The payload
  # is encode_native_wire_json's array JSON (bigint/non-finite sentinels
  # included); BasePlugin still demotes it to the legacy comma-joined plain
  # text so existing plugins keep their split(',') behavior.
  LIST_PARAM_PREFIX = "\u{E000}list:"

  # The JSON array behind a LIST_PARAM_PREFIX wire value, or nil for any
  # other shape. Member types stay native (strings stay JSON strings and
  # are never re-inferred from their text).
  def self.list_param_value(value : String?) : JSON::Any?
    return nil unless value && value.starts_with?(LIST_PARAM_PREFIX)
    decoded = decode_native_wire_json(value[LIST_PARAM_PREFIX.size..])
    decoded.as_a? ? decoded : nil
  rescue JSON::ParseException
    nil
  end

  def self.list_param_members(value : String?) : Array(JSON::Any)?
    list_param_value(value).try(&.as_a)
  end

  # The legacy comma-joined plain text a lossless list marker demotes to on
  # the plugin wire - the text stringify_value produced for each member
  # before #3623.
  def self.list_param_text(members : Array(JSON::Any)) : String
    members.map { |member| member.as_s? || non_string_param_text(member) }.join(",")
  end

  # Prefix marking a param value whose bytes are NOT valid UTF-8 - binary
  # module-arg data such as a slurp+b64decode'd corosync authkey passed as
  # `copy: content:` (bloxberg.corosync_pacemaker, issue #835). The plugin
  # wire is JSON, and a Crystal JSON round trip mangles invalid-UTF-8
  # strings (observed: 32 random authkey bytes became 52 bytes sprinkled
  # with U+FFFD sequences), so real ansible's "content equals what the
  # file already holds -> ok" idempotency check failed here and every run
  # rewrote the file as changed. The executor base64-encodes any param
  # string that fails `valid_encoding?` under this prefix before the
  # config JSON is built (base64 output is pure ASCII, so every later JSON
  # encode/parse round trip - including the remote transport's own - is
  # lossless), and BasePlugin demotes it back to the exact original bytes
  # when the plugin process parses its config. Like the other prefixes,
  # the leading private-use control character namespaces the wire, and
  # user values containing it are escaped at ingress (issue #3622), so
  # real user data cannot be mistaken for the marker.
  BINARY_WIRE_PREFIX = "\u{E000}binary:"

  # Prefix marking a param KEY (set_fact/set_stats args only) whose YAML
  # literal was NOT a string: the JSON encoding of the key's native value
  # rides behind the key's plain text in Task#params' Hash(String, String)
  # wire, so `set_fact: {1: 2}` keeps the int-ness the wire's string keys
  # would otherwise erase (issue #2673). ansible-core's
  # validate_variable_name names that type in its refusal ("Invalid
  # variable name '1' of type 'int'." - and bool/None keys render
  # 'True'/'None' through Python str(), never the YAML spellings
  # "true"/"" Crystal's YAML::Any#to_s gives here), and real's cause
  # segment only carries the key's Origin for the types its YAML loader
  # tags with one (int/float/date/datetime keys do; bool/None keys lose
  # the tag when the loader's bool/None singletons pass through, so real
  # prints `Origin: <unknown>` plus the key's own text for those, and a
  # bare same-line help text with no Origin at all for None). Scoped to
  # the two action plugins that call validate_variable_name on their arg
  # keys (set_fact's fact names, set_stats' `data` keys): every other
  # module's params keep the plain stringified keys they always had, so
  # nothing else on the wire changes. The native payload is JSON text,
  # which every demotion site already treats as plain key text, so a
  # marker that reaches a consumer which never asks still reads as the
  # key's string form.
  VARNAME_KEY_TYPE_PREFIX = "\u{E000}varnamekey:"

  # The JSON::Any behind a VARNAME_KEY_TYPE_PREFIX-marked param key, or
  # nil for a plain string key. The payload is the key's YAML native
  # value (int/float/bool/null, or a date/datetime rendered as its ISO
  # text - JSON has no date type); the type NAME for a date-shaped
  # payload comes from #varname_key_date_type.
  def self.varname_key_native(key : String) : JSON::Any?
    return nil unless key.starts_with?(VARNAME_KEY_TYPE_PREFIX)
    body = key[VARNAME_KEY_TYPE_PREFIX.size..]
    if sep = body.index('\u{E001}')
      body = body[0...sep]
    end
    JSON.parse(body)
  rescue JSON::ParseException
    nil
  end

  # Marks a param key with its native YAML value's JSON encoding (see
  # VARNAME_KEY_TYPE_PREFIX). A Time key (a YAML date/datetime mapping
  # key) has no JSON form, so its ISO text rides as a JSON string and
  # #varname_key_date_type tells it apart from a quoted string key.
  def self.varname_key_marked(text : String, native : JSON::Any, written : String? = nil) : String
    marked = VARNAME_KEY_TYPE_PREFIX + native.to_json + "\u{E001}" + text
    written ? marked + "\u{E002}" + written : marked
  end

  # The key's AS-WRITTEN spelling behind a marked key (the raw YAML key
  # text, template braces included), or nil when the marker carries none
  # (a literal key - its wire text IS its written spelling - or an
  # unmarked key). The cause-Origin scan needs the written spelling: a
  # templated "{{ 1 }}" key rendered to "1" would otherwise match an
  # earlier literal {1: 2} task's key line (issue #2673).
  def self.varname_key_written(key : String) : String?
    return nil unless key.starts_with?(VARNAME_KEY_TYPE_PREFIX)
    sep = key.index('\u{E002}')
    sep ? key[(sep + 1)..] : nil
  end

  # The key text behind a marked key (its plain wire spelling), or the
  # key itself when unmarked.
  def self.varname_key_text(key : String) : String
    return key unless key.starts_with?(VARNAME_KEY_TYPE_PREFIX)
    sep = key.index('\u{E001}')
    return key[VARNAME_KEY_TYPE_PREFIX.size..] unless sep
    text = key[(sep + 1)..]
    written_at = text.index('\u{E002}')
    written_at ? text[0...written_at] : text
  end

  # ansible-core's native_type_name() spelling for a non-string variable
  # name (`of type '<this>'` in validate_variable_name's refusal), or nil
  # for a string key - a string name never carries a type suffix there.
  # A date/datetime payload is a name only when the key was a YAML Time
  # (#varname_key_date_type); a quoted ISO string stays a string.
  def self.varname_key_type_name(native : JSON::Any, key_text : String = "") : String?
    # Decide from the payload value (the key's native JSON form - a
    # YAML Time key's payload is its ISO text), never the wire text:
    # python_yaml_time_text renders a bare date as exactly
    # "YYYY-MM-DD" and a timestamp with a time part after it.
    if (text = native.as_s?) && text.matches?(/\A\d{4}-\d{2}-\d{2}/)
      return varname_key_date_type(text)
    end
    case native.raw
    when Nil          then "NoneType"
    when Bool         then "bool"
    when Int64, Int32 then "int"
    when Float64      then "float"
    when Hash         then "dict"
    when Array        then "list"
    when String
      # A bigint-sentinel payload is an int too wide for Int64 (see
      # yaml_bigint.cr); any other string payload is a plain string
      # name, which never carries a type suffix.
      bigint_digits(native.as_s) ? "int" : nil
    end
  end

  # 'date' / 'datetime' for a YAML Time mapping key (live-verified vs
  # ansible-core 2.21.6: `set_fact: {2026-01-01: 1}` refuses with
  # "Invalid variable name of type 'date'.", a timestamp with
  # 'datetime'), nil for any other key text. The payload key text is the
  # ISO rendering the parser stored: a bare date is date-only, anything
  # carrying a 'T' time part is a datetime.
  def self.varname_key_date_type(key_text : String) : String?
    # A midnight datetime's ISO payload ("2026-01-01T00:00:00") carries
    # a time part even though python_yaml_time_text renders a bare
    # date/date-at-midnight identically - but the payload here is the
    # marker's JSON form, whose bare-date rendering is date-only, so a
    # 'T' separator OR any time text past the date means datetime. A
    # space-separated clock ("2026-01-01 05:00:00") counts too - PyYAML
    # resolves it to a datetime, never a date.
    return nil unless key_text.matches?(/\A\d{4}-\d{2}-\d{2}/)
    # A bare date's payload is exactly "YYYY-MM-DD"; anything longer
    # carries a time part (a timestamp). Deciding from the payload -
    # not the wire text, whose Crystal Time rendering appends
    # " 00:00:00 UTC" even to a bare date - keeps 'date' for dates
    # (live-verified vs 2.21.6).
    key_text.size > 10 ? "datetime" : "date" # a time part (even 'T00:00:00') pushes past the 10-char date
  end

  # The Python type name the tagged YAML key crashes with in the two
  # failure shapes issue #3627 names: TaskArgsChainTemplar's mixed-key
  # sort ("'<' not supported between instances of '_AnsibleTaggedStr'
  # and '<this>'") and ArgumentSpecValidator's unsupported-params join
  # ("sequence item 0: expected str instance, <this> found"). The
  # controller keeps the loader's datatags: bools stay plain bool, None
  # is NoneType, and int/float/date/datetime are _AnsibleTagged* classes.
  def self.key_crash_type_name(native : JSON::Any) : String
    case raw = native.raw
    when Nil          then "NoneType"
    when Bool         then "bool"
    when Int64, Int32 then "_AnsibleTaggedInt"
    when Float64      then "_AnsibleTaggedFloat"
    when String
      if date_type = varname_key_date_type(raw)
        date_type == "date" ? "_AnsibleTaggedDate" : "_AnsibleTaggedDateTime"
      elsif bigint_digits(raw)
        "_AnsibleTaggedInt"
      else
        "str"
      end
    else "str"
    end
  end

  # The controller-side tagged type of a marked date/datetime YAML key,
  # or nil for every other key. A module's arguments are JSON-serialized
  # before dispatch, and a date/datetime mapping key is not JSON-key
  # serializable while the other scalar keys are (issue #3627).
  def self.marked_date_key_type(key : String) : String?
    return nil unless key.starts_with?(VARNAME_KEY_TYPE_PREFIX)
    native = varname_key_native(key) || return nil
    text = native.as_s? || return nil
    date_type = varname_key_date_type(text) || return nil
    date_type == "date" ? "_AnsibleTaggedDate" : "_AnsibleTaggedDateTime"
  end

  # The text a marked non-string key takes when it reaches a module-side
  # consumer (the plugin wire, module argspec validation, invocation):
  # Python json.dumps stringifies bool/int/float keys and writes a None
  # key as "null", which is why the module sees `true`/`1`/`null`.
  def self.module_param_key_text(key : String) : String
    return key unless key.starts_with?(VARNAME_KEY_TYPE_PREFIX)
    native = varname_key_native(key)
    return "null" if native && native.raw.nil?
    varname_key_text(key)
  end

  # Demotes every VARNAME_KEY_TYPE_PREFIX-marked key to the text a
  # module-side consumer sees (see #module_param_key_text). Returns the
  # same hash when no key is marked.
  def self.demote_non_string_param_keys(params : Hash(String, String)) : Hash(String, String)
    return params unless params.each_key.any? { |key| key.starts_with?(VARNAME_KEY_TYPE_PREFIX) }
    params.each_with_object(Hash(String, String).new) do |(key, value), demoted|
      demoted[module_param_key_text(key)] = value
    end
  end

  # Separator + JSON payload suffix on set_stats' `data` param value (see
  # VARNAME_KEY_TYPE_PREFIX): the `data` mapping's OWN keys are what
  # set_stats' action validates (its `for (k, v) in data.items()` loop),
  # and they travel inside the NATIVE_TYPED_PREFIX JSON value, whose keys
  # Crystal's JSON text can only carry as strings - so each sub-key's
  # native YAML value rides behind this suffix as
  # {wire_text: native_json|{"$time": iso_text}} (issue #2673). The
  # executor's set_stats decoder splits it back off before the JSON
  # payload is parsed, so every other consumer of the value is untouched.
  DATA_KEY_TYPES_SUFFIX = "\u{E001}datakeytypes:"

  # The set_stats `data` value's key-type suffix payload, or nil when the
  # value carries none (every non-literal shape). The payload is a JSON
  # object mapping each wire key text to its native JSON value, with a
  # YAML Time key recorded as {"$time": "<iso text>"}.
  def self.data_key_types(value : String) : Hash(String, JSON::Any)?
    at = value.index(DATA_KEY_TYPES_SUFFIX)
    return nil unless at
    parsed = JSON.parse(value[(at + DATA_KEY_TYPES_SUFFIX.size)..])
    parsed.as_h?
  rescue JSON::ParseException
    nil
  end

  # ansible-core validate_variable_name's refusal text for one name,
  # spelled exactly as utils/vars.py builds it (live-verified vs
  # 2.21.6): scalar str/int/float/bool/None names are shown as
  # `'<str(name)>'` and every non-string name gains ` of type '<type>'`;
  # any other type (date/datetime/list/dict) is shown as a bare
  # "Invalid variable name of type '<type>'.", with no name at all. The
  # caller supplies the already-rendered display name and type name (or
  # nil for a string name); quoting goes through ResultDisplay's
  # Python-repr string, which is what f'{name!r}' does to the str()
  # text here.
  def self.invalid_variable_name_text(display : String, type_name : String?, repr_string : String -> String) : String
    type_name && !%w[int float bool NoneType].includes?(type_name) ? "Invalid variable name of type '#{type_name}'." : "Invalid variable name #{repr_string.call(display)}#{type_name ? " of type '#{type_name}'" : ""}."
  end

  # Executor-side encode: passes valid-UTF-8 text through untouched (the
  # common case - no behavior change), base64-wraps everything else.
  def self.encode_binary_wire_value(value : String) : String
    return value if value.valid_encoding?
    BINARY_WIRE_PREFIX + Base64.strict_encode(value)
  end

  # Plugin-side decode: restores the exact original bytes behind an
  # encoded value; anything not carrying the prefix is returned as-is.
  def self.decode_binary_wire_value(value : String) : String
    return value unless value.starts_with?(BINARY_WIRE_PREFIX)
    Base64.decode_string(value[BINARY_WIRE_PREFIX.size..])
  rescue Base64::Error
    value
  end

  # Decodes a NON_STRING_PARAM_PREFIX-prefixed param value back into the
  # native YAML value it was marked from (JSON::Any wrapping Int64/Float64/
  # Bool, or a list/dict from a whole-span template), or nil when the value
  # is not a marked literal. Shared by BasePlugin's param parse (plugin
  # binaries) and the executor/ArgspecValidator side (main executable) -
  # the one file both can require.
  def self.non_string_scalar(value : String?) : JSON::Any?
    return nil unless value && value.starts_with?(NON_STRING_PARAM_PREFIX)
    decode_native_wire_json(value[NON_STRING_PARAM_PREFIX.size..])
  rescue JSON::ParseException
    nil
  end

  # The native value behind a NON_STRING_PARAM_PREFIX marker when it is a
  # real non-string Python value. A plain Python str can ride the same
  # marker (a whole-span template's "[]" or a JSON-looking quoted string),
  # but it still has str's methods and is not iterable as a non-string
  # literal, so action-plugin crash checks must not fire on it.
  def self.non_string_native_scalar(value : String?) : JSON::Any?
    return JSON::Any.new(value) if value && bigint_digits(value)
    native = non_string_scalar(value)
    return nil unless native
    raw = native.raw
    return nil if raw.is_a?(String) && !temporal_wire_info(raw) && !bigint_digits(raw)
    native
  end

  def self.datetime_wire_marker(iso : String, text : String, py_repr : String) : String
    DATETIME_WIRE_PREFIX + {"iso" => iso, "text" => text, "repr" => py_repr}.to_json
  end

  def self.datetime_wire_info(value : String?) : NamedTuple(iso: String, text: String, py_repr: String)?
    return nil unless value && value.starts_with?(DATETIME_WIRE_PREFIX)
    parsed = JSON.parse(value[DATETIME_WIRE_PREFIX.size..])
    hash = parsed.as_h? || return nil
    iso = hash["iso"]?.try(&.as_s?) || return nil
    text = hash["text"]?.try(&.as_s?) || iso
    py_repr = hash["repr"]?.try(&.as_s?) || text
    {iso: iso, text: text, py_repr: py_repr}
  rescue JSON::ParseException
    nil
  end

  # A YAML date/datetime crossing the strings-only wire as a native host
  # object marker (issue #3626). Unlike DATETIME_WIRE_PREFIX's older
  # payload it carries the kind, so "date" and "datetime" stay distinct
  # all the way from a YAML scalar to its Python type/str/isoformat/repr.
  # The payload keys are JSON so a marker never collides with user text.
  def self.temporal_wire_marker(kind : String, iso : String, text : String, py_repr : String) : String
    DATETIME_WIRE_PREFIX + {"kind" => kind, "iso" => iso, "text" => text, "repr" => py_repr}.to_json
  end

  # The marker for a parsed YAML Time scalar: its Python kind, isoformat,
  # str() and repr() travel together (issue #3626).
  def self.temporal_wire_marker_for_time(time : Time) : String
    temporal_wire_marker(
      Krikri.python_yaml_time_kind(time),
      Krikri.python_yaml_time_iso_text(time),
      Krikri.python_yaml_time_text(time),
      Krikri.python_yaml_time_repr(time))
  end

  # The parsed temporal marker, or nil for any other string. A legacy
  # datetime_wire_marker payload (no kind) defaults to "datetime" so the
  # older action-plugin pre-check markers keep working unchanged.
  def self.temporal_wire_info(value : String?) : NamedTuple(kind: String, iso: String, text: String, py_repr: String)?
    return nil unless value && value.starts_with?(DATETIME_WIRE_PREFIX)
    parsed = JSON.parse(value[DATETIME_WIRE_PREFIX.size..])
    hash = parsed.as_h? || return nil
    kind = hash["kind"]?.try(&.as_s?) || "datetime"
    iso = hash["iso"]?.try(&.as_s?) || return nil
    text = hash["text"]?.try(&.as_s?) || iso
    py_repr = hash["repr"]?.try(&.as_s?) || text
    {kind: kind, iso: iso, text: text, py_repr: py_repr}
  rescue JSON::ParseException
    nil
  end

  # A stored variable/result JSON tree can still carry temporal wire
  # markers (a set_fact fact, a registered result); any consumer that dumps
  # the JSON directly instead of decoding into Jinja host objects renders a
  # date/datetime the way Ansible's JSON encoder does - isoformat (issue
  # #3626). Recurses so nested fact/result members stay typed too.
  def self.temporal_json_display(value : JSON::Any) : JSON::Any
    case raw = value.raw
    when String
      if info = temporal_wire_info(raw)
        JSON::Any.new(info[:iso])
      else
        value
      end
    when Array
      JSON::Any.new(raw.map { |item| temporal_json_display(item) })
    when Hash
      JSON::Any.new(raw.transform_values { |item| temporal_json_display(item) })
    else
      value
    end
  end

  # The str/path options whose ACTION plugin inspects the raw argument
  # before its module's argspec runs (issue #3628): copy/assemble/
  # unarchive/fetch/synchronize/group_by/add_host. A native container or
  # datetime must keep its provenance on the wire for those, instead of
  # being pre-rendered as the check_type_str repr the module argspec
  # would produce later, because the action pre-check sees the tagged
  # object first.
  def self.action_precheck_native_option?(module_name : String?, key : String) : Bool
    return false unless module_name
    case module_name.split('.').last
    when "copy"        then key.in?({"dest", "src"})
    when "assemble"    then key.in?({"src", "dest", "regexp", "delimiter"})
    when "unarchive"   then key.in?({"src", "dest", "creates"})
    when "fetch"       then key.in?({"src", "dest"})
    when "synchronize" then key.in?({"src", "dest"})
    when "group_by"    then key.in?({"key", "parents"})
    when "add_host"    then key.in?({"name", "groupname", "groups", "group"})
    when "template"
      key.in?({"src", "dest", "state", "newline_sequence", "variable_start_string", "variable_end_string",
               "block_start_string", "block_end_string", "comment_start_string", "comment_end_string"})
    else false
    end
  end

  # The plain string behind a QUOTED_STRING_PARAM_PREFIX wire value, or nil.
  def self.quoted_string_scalar(value : String?) : String?
    return nil unless value && value.starts_with?(QUOTED_STRING_PARAM_PREFIX)
    parsed = JSON.parse(value[QUOTED_STRING_PARAM_PREFIX.size..])
    parsed.as_s?
  rescue JSON::ParseException
    nil
  end

  # The decoded native value behind a NATIVE_TYPED_PREFIX wire string, or
  # nil for any other shape. Shared so every consumer (argspec
  # validation, the assert action plugin) reads a marked container the
  # same way.
  def self.native_typed_scalar(value : String?) : JSON::Any?
    return nil unless value && value.starts_with?(NATIVE_TYPED_PREFIX)
    decode_native_wire_json(value[NATIVE_TYPED_PREFIX.size..])
  rescue JSON::ParseException
    nil
  end

  # Same decode for a NON_STRING_MEMBER_PREFIX-prefixed list member (or a
  # single-member list whose whole wire value carries the member prefix).
  def self.non_string_member_scalar(value : String?) : JSON::Any?
    return nil unless value && value.starts_with?(NON_STRING_MEMBER_PREFIX)
    decode_native_wire_json(value[NON_STRING_MEMBER_PREFIX.size..])
  rescue JSON::ParseException
    nil
  end

  # The members of a list param value in wire order: a lossless
  # LIST_PARAM_PREFIX marker decodes directly (issue #3623), while the
  # legacy comma-joined form still decodes each NON_STRING_MEMBER_PREFIX
  # member as its native scalar and every other member as plain text.
  # nil when the value carries neither marker - a plain string or a
  # whole-value scalar literal (which rides NON_STRING_PARAM_PREFIX
  # instead and stays #non_string_scalar's business). Lets a plugin's
  # per-member type checking see native types after @params demotion.
  def self.non_string_list_members(value : String?) : Array(JSON::Any)?
    if members = list_param_members(value)
      return members
    end
    return nil unless value && value.includes?(NON_STRING_MEMBER_PREFIX)
    value.split(',').map do |part|
      non_string_member_scalar(part) || JSON::Any.new(part)
    end
  end

  # The plain string form a marked literal demotes to on the plugin wire.
  # Bools render as Python str() ("True"/"False") - what Ansible's argspec
  # finalization puts on the wire for a str-typed option carrying a native
  # bool literal (live-verified vs 2.21.6: `cmd: false` executes the literally-
  # named "False", rc 2 ENOENT) - matching #python_str_scalar, whose
  # template's-dest note records the same behavior live-verified against
  # 2.21.6. Floats use Python str(float) (so 1.0e-7 is "1e-07", not
  # Crystal's "1.0e-7") and non-finite values name themselves inf/nan. A
  # marked nil (YAML `key:` with no value) demotes to "" like
  # stringify_value's own Nil case - the explicit-null argspec flow handles
  # real Nones.
  def self.non_string_param_text(native : JSON::Any) : String
    # A marked container demotes to the encoded JSON text (non-finite
    # floats keep the wire sentinel strings): JSON::Any#to_s is its raw
    # value's Crystal to_s (a Hash#to_s-style rendering), not JSON, and a
    # consumer that parses the demoted text (uri's form-multipart body
    # check) would otherwise see a plain string.
    case native.raw
    when Bool         then native.as_bool ? "True" : "False"
    when Int64, Int32 then native.raw.to_s
    when Float64      then python_float_text(native.as_f)
    when Nil          then ""
    when Hash, Array  then encode_native_wire_json(native)
    when String
      if digits = bigint_digits(native.as_s)
        digits
      else
        temporal_wire_info(native.as_s).try(&.[:text]) || native.as_s
      end
    else native.to_s
    end
  end

  # Python str(float): repr's shortest round-trip spelling, with str()'s
  # lower-case names for the non-finite values and repr's two-digit signed
  # exponent. Shared by param demotion and the plugin-side Python-message
  # formatters. Python stays in plain decimal up to 1e16 (e.g.
  # repr(1234567890123456.7) == "1234567890123456.8"), where Crystal's
  # Float64#to_s already switched to e-notation at 1e15.
  def self.python_float_text(value : Float64) : String
    return "inf" if value.infinite? == 1
    return "-inf" if value.infinite? == -1
    return "nan" if value.nan?
    return "-0.0" if value.zero? && (1.0 / value) < 0
    if value == value.trunc && value.abs < 1e16
      "#{value.trunc.to_i64}.0"
    else
      text = value.to_s
      if e_pos = text.index('e')
        if value.abs >= 1e-4 && value.abs < 1e16
          decimal_float_text(text, e_pos)
        else
          scientific_float_text(text, e_pos)
        end
      else
        text
      end
    end
  end

  private def self.decimal_float_text(text : String, e_pos : Int32) : String
    mantissa = text[0...e_pos]
    exponent = text[(e_pos + 1)..].to_i
    negative = mantissa.starts_with?('-')
    mantissa = mantissa[1..] if negative
    int_part, _, frac_part = mantissa.partition('.')
    digits = int_part + frac_part
    point = int_part.size + exponent
    expanded =
      if point <= 0
        "0.#{"0" * -point}#{digits}"
      elsif point >= digits.size
        "#{digits}#{"0" * (point - digits.size)}.0"
      else
        "#{digits[0...point]}.#{digits[point..]}"
      end
    negative ? "-#{expanded}" : expanded
  end

  private def self.scientific_float_text(text : String, e_pos : Int32) : String
    mantissa = text[0...e_pos].sub(/\.0\z/, "").sub(/\.\z/, "")
    exponent = text[(e_pos + 1)..]
    sign = exponent.starts_with?('-') ? "-" : "+"
    digits = exponent.lstrip("+-").rjust(2, '0')
    "#{mantissa}e#{sign}#{digits}"
  end

  # The plugin-side view of BasePlugin#initialize's param parse, for the
  # callers that read the RAW config JSON rather than the demoted
  # @params hash - the FactsGatherer behind `setup:`/`facts:` does
  # exactly that, and used to see a `gather_timeout: 75` written
  # unquoted in the playbook as the literal STRING
  # "nonstring:75" (the parser's marker rides the strings-only
  # wire), so a type-specific read failed the module with "argument
  # 'gather_timeout' is of type str and we were unable to convert to
  # int" where Ansible - which converts the native int - happily
  # gathers. Restores each marked literal to the JSON value it stood
  # for, exactly as the demotion sites above do, so a reader sees the
  # same numbers/lists/strings the playbook actually wrote.
  def self.restore_native_param_values(params : JSON::Any?) : JSON::Any?
    hash = params.try(&.as_h?)
    return params unless hash
    marked = hash.each_value.any? do |value|
      text = value.as_s?
      text && (text.starts_with?(LIST_PARAM_PREFIX) || text.includes?(NON_STRING_PARAM_PREFIX) || text.includes?(NON_STRING_MEMBER_PREFIX) || text.includes?(QUOTED_STRING_PARAM_PREFIX))
    end
    return params unless marked

    JSON::Any.new(hash.transform_values { |value| restore_native_param_value(value) })
  end

  # One param value's restoration: a whole-value marked literal goes
  # back to the JSON value it encoded (an int/float/bool keeps its
  # type, which is the whole point - a JSON number no longer looks like
  # a string to as_i64?/as_bool?), and a comma-joined list's marked
  # members go back to their own plain text. Anything unmarked is
  # returned untouched.
  private def self.restore_native_param_value(value : JSON::Any) : JSON::Any
    text = value.as_s?
    return value unless text
    if members = list_param_members(text)
      return JSON::Any.new(members)
    end
    if native = non_string_scalar(text)
      return native
    end
    if quoted = quoted_string_scalar(text)
      return JSON::Any.new(quoted)
    end
    return value unless text.includes?(NON_STRING_MEMBER_PREFIX)

    JSON::Any.new(text.split(',').map do |part|
      JSON::Any.new(non_string_param_text(non_string_member_scalar(part) || JSON::Any.new(part)))
    end)
  end

  # Executor-side demotion: every param value the parser marked as a
  # non-string YAML literal is stripped back to its plain string form, so
  # the spec checks (and every other executor-side consumer) see exactly
  # the text they always did. Returns the same hash object when nothing is
  # marked (the common case - no copying).
  def self.strip_non_string_param_markers(params : Hash(String, String), demote_keys : Bool = false) : Hash(String, String)
    value_marked = params.each_value.any? do |v|
      v.starts_with?(LIST_PARAM_PREFIX) || v.includes?(NON_STRING_PARAM_PREFIX) || v.includes?(NON_STRING_MEMBER_PREFIX) || v.includes?(QUOTED_STRING_PARAM_PREFIX)
    end
    key_marked = params.each_key.any? { |k| k.starts_with?(VARNAME_KEY_TYPE_PREFIX) }
    return params unless value_marked || key_marked
    stripped = value_marked ? params.transform_values { |value| strip_non_string_markers_in_value(value) } : params
    # Keys survive by default: controller-side validation needs the native
    # key type to reproduce Ansible's Python join/sort crashes (issue
    # #3627), and only module-side consumers ask for the stringified text.
    return stripped unless demote_keys && key_marked
    demote_non_string_param_keys(stripped)
  end

  # Demotes every non-string marker in ONE param value: a whole-value
  # marked literal (either prefix at the very start, its JSON payload
  # consuming the entire rest) back to its plain scalar text, and - since
  # the parser's comma-joined list branch marks non-string MEMBERS in
  # place - marked members inside a comma-joined list back to their own
  # plain text. The comma-join invariant (a scalar JSON payload never
  # contains a comma) keeps the split exact, and a marker occurrence whose
  # payload does not parse as a complete JSON document can only sit in a
  # member position ("\u{E000}nonmember:7,g1"), so the member path takes
  # over.
  def self.strip_quoted_string_markers(params : Hash(String, String)) : Hash(String, String)
    marked = params.each_value.any? { |v| v.starts_with?(QUOTED_STRING_PARAM_PREFIX) }
    return params unless marked
    params.transform_values { |value| quoted_string_scalar(value) || value }
  end

  def self.strip_non_string_markers_in_value(value : String) : String
    if quoted = quoted_string_scalar(value)
      return quoted
    end
    if members = list_param_members(value)
      return list_param_text(members)
    end
    return value unless value.includes?(NON_STRING_PARAM_PREFIX) || value.includes?(NON_STRING_MEMBER_PREFIX)
    if (native = non_string_scalar(value)) || (native = non_string_member_scalar(value))
      return non_string_param_text(native)
    end
    value.split(',').map do |part|
      if (native = non_string_scalar(part)) || (native = non_string_member_scalar(part))
        non_string_param_text(native)
      else
        part
      end
    end.join(',')
  end

  # Ansible's action-plugin presence test for one required task argument:
  # `self._task.args.get(name, None)` compared against None, so the key
  # must exist and hold a non-None value - an explicitly null param counts
  # as absent while an empty string does not. The executor's strings-only
  # param wire carries Python None as NONE_SENTINEL (an explicit YAML null
  # or a whole-span null template), which is what this compares against.
  def self.action_arg_given?(params : Hash(String, String), key : String) : Bool
    value = params[key]?
    !value.nil? && value != NONE_SENTINEL
  end

  # AnsibleModule's required_by check (module_utils/common/validation.py's
  # check_required_by) - the ONE place that decides which requirement fails
  # and how it reads. Each parameter is tested through `given`, because the
  # two wires carry a natively-None value differently: the executor's
  # string wire keeps NONE_SENTINEL (#action_arg_given?), a plugin's demoted
  # params their own null bookkeeping (BasePlugin#param_given?). Unlike
  # every other argument-spec check (required_one_of/required_together/
  # required_arguments all count a bare key), this one reads a None value as
  # ABSENT, so a whole-span null template (`name: "{{ service_name }}"` over
  # a null default - chameleon.docker_service's own defaults, issue #2437)
  # satisfies nothing. `context` carries the "found in ..." suffix the
  # sub-spec callers in arg_spec.py's _validate_sub_spec add.
  def self.required_by_error(requirements : Enumerable({String, Array(String)}),
                             given : String -> Bool,
                             context : String? = nil) : String?
    requirements.each do |key, required|
      next unless given.call(key)
      missing = required.reject { |name| given.call(name) }
      next if missing.empty?
      return required_by_message(key, missing, context)
    end
    nil
  end

  # check_required_by's wording, shared with the emitters whose trigger is a
  # module decision rather than an argument-spec check (docker_compose_v2's
  # parsed definition:), so the sentence cannot drift apart.
  def self.required_by_message(trigger : String, missing : Array(String), context : String? = nil) : String
    message = "missing parameter(s) required by '#{trigger}': #{missing.join(", ")}"
    context ? "#{message} found in #{context}" : message
  end

  # The action-plugin required-arg failure text for the modules whose
  # action plugin checks src/dest itself, before the module's argument spec
  # ever runs (ansible-core's copy.py, assemble.py, template.py,
  # unarchive.py and fetch.py all raise their own AnsibleActionFail there).
  # ONE decision, so the executor-side argspec preflight and the
  # plugin-side fetch preflight cannot word or order it differently.
  #
  # Each caller supplies its own plugin's presence answers, because the
  # checks differ: copy tests Python TRUTHINESS (so false/0/"" are absent
  # too) and only reaches its dest half once src/content is given, and the
  # rest are `source is None or dest is None` None checks over both args
  # (template.py never reads content at all).
  def self.action_required_src_dest_message(module_name : String, src_present : Bool, dest_present : Bool, content_present : Bool = false) : String?
    case module_name
    when "ansible.builtin.copy"
      copy_required_args_message(src_present, dest_present, content_present)
    when "ansible.builtin.unarchive"
      none_required_args_message("src (or content) and dest are required", src_present, dest_present)
    when "ansible.builtin.template", "ansible.builtin.assemble", "ansible.builtin.fetch"
      none_required_args_message("src and dest are required", src_present, dest_present)
    end
  end

  # copy.py's `not source and content is None` / `not dest`, in that order.
  private def self.copy_required_args_message(src_present : Bool, dest_present : Bool, content_present : Bool) : String?
    return "src (or content) is required" unless content_present || src_present
    return "dest is required" unless dest_present
    nil
  end

  # The `source is None or dest is None` plugins (template.py,
  # assemble.py, unarchive.py, fetch.py), which only differ in wording.
  # template.py never reads content at all, so a content: with no src is
  # still the action-level "src and dest are required" failure.
  private def self.none_required_args_message(msg : String, src_present : Bool, dest_present : Bool) : String?
    src_present && dest_present ? nil : msg
  end

  # unarchive's missing-source wording (unarchive.py:1090-1097): a source
  # that was supposed to be copied over from the controller never arrived,
  # so it "failed to transfer", while a remote_src source that is not on
  # the target "does not exist". ONE place, so the module's own src check
  # and the staging failures that reuse the same wording cannot drift
  # apart; `detail` appends a caller's own reason after a colon exactly
  # the way unarchive's "failed to transfer: <reason>" reads.
  def self.unarchive_source_failure_message(src : String, remote_src : Bool, detail : String? = nil) : String
    message = remote_src ? "Source '#{src}' does not exist" : "Source '#{src}' failed to transfer"
    detail ? "#{message}: #{detail}" : message
  end

  # Python truthiness of a native JSON value: false/0/0.0/None, empty
  # strings/containers falsy, everything else truthy. The ONE definition
  # shared by the executor-side wire check and BasePlugin's per-param
  # view (issue #3630: the two used to disagree on marked containers and
  # marked None).
  def self.python_native_truthy?(native : JSON::Any) : Bool
    case raw = native.raw
    when Bool         then raw
    when Int64, Int32 then raw != 0
    when Float64      then raw != 0.0
    when Nil          then false
    when String       then !raw.empty?
    when Hash         then !native.as_h.empty?
    when Array        then !native.as_a.empty?
    else                   true
    end
  end

  # Python truthiness of a task-param value, native-type aware: a marked
  # non-string literal (or lossless list) carries its own truthiness
  # (false/0/0.0, None, and empty containers are falsy exactly like in
  # Python), a nil/absent param is falsy, and a plain string is falsy
  # only when empty - matching Python's bool("") without changing what
  # any existing plugin saw (they got the same "" before).
  def self.python_param_truthy?(value : String?) : Bool
    return false if value.nil? || value.empty?
    if native = non_string_scalar(value)
      return python_native_truthy?(native)
    end
    if members = list_param_members(value)
      return !members.empty?
    end
    true
  end

  # Python's int() over one action-plugin argument, as ansible-core's
  # wait_for_connection action plugin applies it to each of its four
  # numeric args before anything else runs. The param wire is
  # strings-only, so the YAML type survives only through the markers
  # above; a literal `timeout: 5` is a native int (int() is a no-op), an
  # unquoted `timeout: 1.9` truncates to 1, `timeout: true` becomes 1,
  # and an explicit null is int(None)'s TypeError - never the "invalid
  # literal" ValueError the bare text would produce. Returns
  # {converted, nil} or {nil, python_exception_text}; a value too wide
  # for Int128 (which Python's arbitrary-precision int() accepts) comes
  # back as Int128::MAX/MIN, far past every consumer's own bound (see
  # plugins/wait_for_connection.cr's timedelta/time.sleep checks).
  def self.python_int_arg(value : String?, default : Int64 = 0) : {Int128?, String?}
    return {default.to_i128, nil} if value.nil?
    return {nil, python_int_none_type_error} if value == NONE_SENTINEL

    if native = non_string_scalar(value)
      return python_int_from_native(native)
    end
    # A parser comma-joined YAML list (`timeout: [1]`) - members keep
    # their member marker, and Python's int() refuses the list itself.
    # (A list of plain strings is comma-joined indistinguishably from one
    # string and cannot be detected here.)
    return {nil, python_int_type_error("_AnsibleTaggedList")} if non_string_list_members(value)

    if digits = bigint_digits(value)
      return python_int_from_digits(digits)
    end
    python_int_from_string(value)
  end

  private def self.python_int_none_type_error : String
    python_int_type_error("NoneType")
  end

  private def self.python_int_type_error(type_name : String) : String
    "int() argument must be a string, a bytes-like object or a real number, not '#{type_name}'"
  end

  # Python's timedelta.seconds: the whole seconds component of a day-long
  # normalisation (timedelta(seconds=65).seconds == 65,
  # timedelta(seconds=3665).seconds == 3665, one day later it wraps to 0).
  # Crystal's Time::Span#seconds is the 0..59 COMPONENT instead, so an
  # elapsed read that uses it wraps every minute.
  def self.python_timedelta_seconds(span : Time::Span) : Int64
    span.total_seconds.to_i64 % 86_400
  end

  private def self.python_int_from_native(native : JSON::Any) : {Int128?, String?}
    case native.raw
    when Bool    then {native.as_bool ? 1_i128 : 0_i128, nil}
    when Int64   then {native.as_i64.to_i128, nil}
    when Float64 then python_int_from_float(native.as_f)
    when Array   then {nil, python_int_type_error("_AnsibleTaggedList")}
    when Hash    then {nil, python_int_type_error("_AnsibleTaggedDict")}
    when Nil     then {nil, python_int_none_type_error}
    else              python_int_from_string(native.as_s)
    end
  end

  private def self.python_int_from_float(value : Float64) : {Int128?, String?}
    return {nil, "cannot convert float NaN to integer"} if value.nan?
    return {nil, "cannot convert float infinity to integer"} if value.infinite?
    begin
      {value.to_i128, nil}
    rescue
      # int() truncates any finite float, however large; the caller's own
      # bound check reports real's "too large" error for the result.
      {value < 0 ? Int128::MIN : Int128::MAX, nil}
    end
  end

  private def self.python_int_from_digits(digits : String) : {Int128?, String?}
    if parsed = digits.to_i128?
      {parsed, nil}
    else
      {digits.starts_with?('-') ? Int128::MIN : Int128::MAX, nil}
    end
  end

  # Python's int(str) strips only Py_UNICODE_ISSPACE characters: ASCII
  # whitespace, U+0085 and the Unicode Zs/Zl/Zp categories. The U+001C..1F
  # separators that str.isspace (and decimal.Decimal) also strip are rejected
  # by int() itself, so they are not part of this set.
  def self.python_int_whitespace?(char : Char) : Bool
    char.ascii_whitespace? || char.ord == 0x85 || Unicode.whitespace?(char)
  end

  # decimal.Decimal trims Python str.isspace(), adding the U+001C..1F
  # separators to int()'s whitespace set.
  def self.python_decimal_whitespace?(char : Char) : Bool
    python_int_whitespace?(char) || (0x1c <= char.ord <= 0x1f)
  end

  # Unicode decimal (category Nd) digit ranges, each holding one or more
  # aligned 0..9 blocks. int() and Decimal() accept only Nd digits, never the
  # Nl/No characters Char#number? also matches. Generated from Python 3.13's
  # unicodedata.
  PYTHON_DECIMAL_DIGIT_RANGES = [
    {0x0030, 0x0039}, {0x0660, 0x0669}, {0x06F0, 0x06F9}, {0x07C0, 0x07C9},
    {0x0966, 0x096F}, {0x09E6, 0x09EF}, {0x0A66, 0x0A6F}, {0x0AE6, 0x0AEF},
    {0x0B66, 0x0B6F}, {0x0BE6, 0x0BEF}, {0x0C66, 0x0C6F}, {0x0CE6, 0x0CEF},
    {0x0D66, 0x0D6F}, {0x0DE6, 0x0DEF}, {0x0E50, 0x0E59}, {0x0ED0, 0x0ED9},
    {0x0F20, 0x0F29}, {0x1040, 0x1049}, {0x1090, 0x1099}, {0x17E0, 0x17E9},
    {0x1810, 0x1819}, {0x1946, 0x194F}, {0x19D0, 0x19D9}, {0x1A80, 0x1A89},
    {0x1A90, 0x1A99}, {0x1B50, 0x1B59}, {0x1BB0, 0x1BB9}, {0x1C40, 0x1C49},
    {0x1C50, 0x1C59}, {0xA620, 0xA629}, {0xA8D0, 0xA8D9}, {0xA900, 0xA909},
    {0xA9D0, 0xA9D9}, {0xA9F0, 0xA9F9}, {0xAA50, 0xAA59}, {0xABF0, 0xABF9},
    {0xFF10, 0xFF19}, {0x104A0, 0x104A9}, {0x10D30, 0x10D39}, {0x11066, 0x1106F},
    {0x110F0, 0x110F9}, {0x11136, 0x1113F}, {0x111D0, 0x111D9}, {0x112F0, 0x112F9},
    {0x11450, 0x11459}, {0x114D0, 0x114D9}, {0x11650, 0x11659}, {0x116C0, 0x116C9},
    {0x11730, 0x11739}, {0x118E0, 0x118E9}, {0x11950, 0x11959}, {0x11C50, 0x11C59},
    {0x11D50, 0x11D59}, {0x11DA0, 0x11DA9}, {0x11F50, 0x11F59}, {0x16A60, 0x16A69},
    {0x16AC0, 0x16AC9}, {0x16B50, 0x16B59}, {0x1D7CE, 0x1D7FF}, {0x1E140, 0x1E149},
    {0x1E2F0, 0x1E2F9}, {0x1E4F0, 0x1E4F9}, {0x1E950, 0x1E959}, {0x1FBF0, 0x1FBF9},
  ]

  # The 0..9 value of a Unicode category Nd digit; nil for every other char,
  # including No/Nl numerics such as superscripts and Roman numerals.
  def self.python_decimal_digit_value(char : Char) : Int32?
    cp = char.ord
    return cp - '0'.ord if '0' <= char <= '9'
    low = 0
    high = PYTHON_DECIMAL_DIGIT_RANGES.size - 1
    while low <= high
      mid = (low + high) // 2
      first, last = PYTHON_DECIMAL_DIGIT_RANGES[mid]
      if cp < first
        high = mid - 1
      elsif cp > last
        low = mid + 1
      else
        return (cp - first) % 10
      end
    end
    nil
  end

  def self.python_translate_decimal_digits(text : String) : String
    String.build do |io|
      text.each_char do |char|
        if digit = python_decimal_digit_value(char)
          io << ('0'.ord + digit).unsafe_chr
        else
          io << char
        end
      end
    end
  end

  # A string as CPython int(str) reads it: its whitespace stripped and every
  # Unicode decimal digit mapped to ASCII.
  def self.python_int_text(text : String) : String
    python_translate_decimal_digits(text.strip { |char| python_int_whitespace?(char) })
  end

  # A string as ansible's Decimal-based int checker reads it (Decimal trims
  # Python str.isspace() and accepts category Nd digits).
  def self.python_decimal_text(text : String) : String
    python_translate_decimal_digits(text.strip { |char| python_decimal_whitespace?(char) })
  end

  # int(str) accepts optional surrounding Unicode whitespace, an optional
  # sign, any Unicode decimal digit, and single underscores BETWEEN digits
  # (int('١٢') == 12, int('\u00a01') == 1; int('_1')/int('1_')/int('1__0')
  # are ValueErrors). The error text carries the operand verbatim; callers
  # that need a proper Python repr of it re-render it themselves.
  def self.python_int_from_string(text : String) : {Int128?, String?}
    stripped = text.strip { |char| python_int_whitespace?(char) }
    body = stripped
    if body.starts_with?('+') || body.starts_with?('-')
      body = body[1..]
    end
    unless python_int_digits?(body)
      return {nil, "invalid literal for int() with base 10: '#{text}'"}
    end
    digits = python_translate_decimal_digits(body).delete('_')
    digits = "-#{digits}" if stripped.starts_with?('-')
    python_int_from_digits(digits)
  end

  private def self.python_int_digits?(body : String) : Bool
    return false if body.empty?
    previous_underscore = true
    body.each_char do |char|
      if char == '_'
        return false if previous_underscore
        previous_underscore = true
      elsif !python_decimal_digit_value(char).nil?
        previous_underscore = false
      else
        return false
      end
    end
    !previous_underscore
  end

  # Ansible's boolean(value, strict=False) (the Ansible module
  # convert_bool.py) answering TRUE - the exact predicate the assemble
  # action plugin applies to remote_src to pick between its module branch
  # (truthy: the assemble module itself runs and re-converts remote_src
  # with its own strict type: bool, which can then only ever succeed) and
  # its controller-side branch (everything else: falsy spellings, invalid
  # spellings like 'timjjr', explicit None, native 2/0.5 - boolean()
  # returns False for all of them under strict=False, so the action
  # assembles locally and delegates the placement to the copy module,
  # whose spec - with remote_src STRIPPED - is what validates the rest).
  # Only BOOLEANS_TRUE counts: the spellings y/yes/on/1/true/t
  # (lowercased, whitespace-stripped) and the native true/1/1.0.
  def self.lenient_boolean_true?(value : String?) : Bool
    return false if value.nil? || value.empty? || value == NONE_SENTINEL
    if native = non_string_scalar(value)
      case native.raw
      when Bool    then native.as_bool
      when Int64   then native.as_i64 == 1
      when Float64 then native.as_f == 1.0
      else              false
      end
    else
      %w[y yes on 1 true t].includes?(value.downcase.strip)
    end
  end

  # Python str() of a marked non-string scalar - the coercion Ansible's action
  # plugins effectively put dest/src through when they use a non-string
  # literal as text (template's `dest: true` writes a file named "True",
  # not "true" - live-verified vs 2.21.6; int/float spellings are
  # identical to the demoted text).
  def self.python_str_scalar(native : JSON::Any) : String
    case native.raw
    when Bool then native.as_bool ? "True" : "False"
    when Nil  then "None"
    else           non_string_param_text(native)
    end
  end

  # The Python type name CPython's str.join puts in its own "sequence item
  # N: expected str instance, X found" TypeError - the message Ansible's
  # debconf module dies with when a non-string `value:` literal reaches its
  # `' '.join([pkg, question, vtype, value])` (debconf.py:179, live-verified
  # vs 2.21.6). These values are PLAIN Python objects by then - the same
  # `value:` literal that would be reported as an _AnsibleTaggedInt in an
  # "'X' object has no attribute" crash names plain `int` here - so this is
  # the builtin name, unlike #python_value_type_name.
  def self.python_join_type_name(native : JSON::Any) : String
    case native.raw
    when Int64, Int32 then "int"
    when Float64      then "float"
    when Bool         then "bool"
    when Nil          then "NoneType"
    when Hash         then "dict"
    when Array        then "list"
    when String       then bigint_digits(native.as_s) ? "int" : "str"
    else                   native.raw.class.to_s
    end
  end

  # The Python type name ansible-core 2.21.6 reports for ANY value in an
  # "'X' object has no attribute ..." crash: YAML ints/floats arrive
  # natively tagged (_AnsibleTaggedInt/_AnsibleTaggedFloat), bools/None are
  # plain Python types, containers are tagged, temporal markers keep their
  # date/datetime tag, and ordinary strings are plain str (live-verified
  # vs 2.21.6; issue #3633 fixed the old String-vs-str split).
  def self.python_value_type_name(native : JSON::Any) : String
    case native.raw
    when Int64, Int32 then "_AnsibleTaggedInt"
    when Float64      then "_AnsibleTaggedFloat"
    when Bool         then "bool"
    when Nil          then "NoneType"
    when Hash         then "_AnsibleTaggedDict"
    when Array        then "_AnsibleTaggedList"
    when String
      if info = temporal_wire_info(native.as_s)
        info[:kind] == "date" ? "_AnsibleTaggedDate" : "_AnsibleTaggedDateTime"
      elsif bigint_digits(native.as_s)
        "_AnsibleTaggedInt"
      else
        "str"
      end
    else "str"
    end
  end

  # The FULL Python class path Ansible reports for a non-string value in
  # its AddHost result field validation ("AddHost.host_name must be
  # <class 'str'> instead of <class '<type>'>"): datatag-wrapped YAML
  # scalars AND containers are fully qualified, plain Python bool/NoneType
  # are not (live-verified vs 2.21.6 for int, float, bool, dict and
  # list).
  def self.python_value_class_path(native : JSON::Any) : String
    type_name = python_value_type_name(native)
    type_name.starts_with?("_AnsibleTagged") ? "ansible.module_utils._internal._datatag.#{type_name}" : type_name
  end

  # Prefix marking a string as the decimal text of an integer too wide for
  # Int64 (RSA moduli, EC coordinates, big certificate serial numbers).
  # JSON::Any's raw union tops out at Int64, so such a value cannot exist
  # as a number in the engine's result world: a module that returns a
  # Python int beyond Int64 reaches the controller as bare digits on the
  # JSON wire, the bigint-aware parse (Krikri::BigJson) stores it as this
  # marked string, and every renderer that prints a value to a user
  # (ResultDisplay's dumps, PyDump, the filters, string interpolation)
  # prints it as bare unquoted digits again - the exact text Ansible's
  # Python ints produce. The engine side (krikri-jinja) turns the marked
  # string into a real BigIntValue for templating/tests/comparisons; its
  # canonical constant is KrikriJinja::BIGINT_SENTINEL_PREFIX, duplicated
  # here because the plugin binaries (which also emit wide integers, and
  # mark them with this prefix before BasePlugin's wire rewrite unquotes
  # them) link neither that shard nor the jinja engine. The private-use
  # control character namespaces the wire, and user values containing it
  # are escaped at ingress (issue #3622), so real string data cannot be
  # mistaken for the marker.
  BIGINT_SENTINEL_PREFIX = "\u{E000}bigint:"

  # The decimal digits a BIGINT_SENTINEL_PREFIX-marked string carries
  # (sign included), or nil when the text is not a marked value. A prefix
  # occurrence with a non-integer payload (only possible via hostile
  # string data, never via the parse boundary) is not a bigint.
  def self.bigint_digits(text : String?) : String?
    return nil unless text
    digits = if text.starts_with?(BIGINT_SENTINEL_PREFIX)
               text[BIGINT_SENTINEL_PREFIX.size..]
             elsif text.starts_with?(PLUGIN_BIGINT_SENTINEL_PREFIX)
               text[PLUGIN_BIGINT_SENTINEL_PREFIX.size..]
             else
               return nil
             end
    digits.matches?(/\A-?(0|[1-9]\d*)\z/) ? digits : nil
  end

  # The bigint-sentinel check over a JSON::Any node: the decimal digits
  # when the node is a marked string, nil otherwise.
  def self.bigint_digits(value : JSON::Any) : String?
    bigint_digits(value.as_s?)
  end

  # Builds the marked string for a decimal integer too wide for Int64.
  def self.bigint_sentinel(digits : String) : String
    BIGINT_SENTINEL_PREFIX + digits
  end

  # Rewrites every BIGINT_SENTINEL_PREFIX-marked string in serialized
  # JSON text to its bare digits: the wire form a module's Python int
  # takes. Used by BasePlugin#run_and_capture (plugin result -> wire) and
  # by the serializers that have no per-node hook (Crystal's own
  # JSON::Any#to_pretty_json, whose quoted-sentinel bytes this post-
  # processes back to unquoted digits).
  def self.unquote_bigint_json(text : String) : String
    return text unless text.includes?(BIGINT_SENTINEL_PREFIX)
    text.gsub(/"\x{E000}bigint:(-?(?:0|[1-9]\d*))"/) { $1 }
  end

  # A Python dict's non-string key travels through the engine and the
  # host's string-keyed JSON model as a marked key string
  # (KrikriJinja::KEY_MARKER, "\u0000", duplicated here because the plugin
  # binaries link neither the shard nor the engine). YAML resolves an
  # unquoted scalar mapping key to a Python int/bool/None/float too, so the
  # loader marks those keys the same way (issue #2801) the engine's own
  # dict literals already carry. The payload after `<kind>:` is the
  # Python/JSON text of the key: decimal digits for i, true/false for b,
  # Python's float repr for f, empty for n.
  KEY_MARKER = "\u0000"

  # The parsed (kind, payload) of a marked key, or nil for an unmarked or
  # malformed one. Kinds this model never produces (u, t, s) stay unmarked
  # text: their Python form is not recoverable here.
  def self.key_marker_parts(key : String) : {Char, String}?
    return nil unless key.starts_with?(KEY_MARKER)
    body = key[KEY_MARKER.size..]
    return {body[0], ""} if body == "n"
    kind = body[0]?
    return nil unless kind && body[1]? == ':'
    payload = body[2..]
    valid_key_payload?(kind, payload) ? {kind, payload} : nil
  end

  # Whether *payload* is the well-formed text of one marked-key kind.
  private def self.valid_key_payload?(kind : Char, payload : String) : Bool
    case kind
    when 'i' then payload.matches?(/\A-?(0|[1-9]\d*)\z/)
    when 'b' then payload == "true" || payload == "false"
    when 'f' then !payload.to_f64?.nil?
    when 'n' then payload.empty?
    else          false
    end
  end

  # The Python value a marked key stands for, as the JSON node a filter
  # returns it in: a too-wide int becomes the bigint sentinel string, which
  # every renderer prints as bare digits and the engine re-reads as an int.
  def self.key_marker_value(key : String) : JSON::Any?
    parts = key_marker_parts(key)
    return nil unless parts
    kind, payload = parts
    case kind
    when 'i'
      if n = payload.to_i64?
        JSON::Any.new(n)
      else
        JSON::Any.new(bigint_sentinel(payload))
      end
    when 'f' then JSON::Any.new(payload.to_f64)
    when 'b' then JSON::Any.new(payload == "true")
    else          JSON::Any.new(nil)
    end
  end

  # A marked key's Python repr: digits bare, True/False/None spelled as
  # repr does (unlike json.dumps, which lower-cases bool/null).
  def self.key_marker_repr(key : String) : String?
    parts = key_marker_parts(key)
    return nil unless parts
    kind, payload = parts
    case kind
    when 'i' then payload
    when 'f' then payload
    when 'b' then payload == "true" ? "True" : "False"
    else          "None"
    end
  end

  # A marked key's text as json.dumps writes it: every non-string key is
  # stringified, so an int key becomes its digits and bool/null keep JSON's
  # own lower-case spellings. That string is also what json.dumps sorts by.
  def self.key_marker_str(key : String) : String?
    parts = key_marker_parts(key)
    return nil unless parts
    kind, payload = parts
    kind == 'n' ? "null" : payload
  end

  # A marked key's text in a callback result dump: the callback's
  # fallback-to-str JSON profile stringifies a Python None key with
  # str(None) -> "None", while int/float/bool keys keep json.dumps'
  # spellings; that text is also what the dump sorts by (issues #3939,
  # #3970).
  def self.key_marker_display_str(key : String) : String?
    parts = key_marker_parts(key)
    return nil unless parts
    kind, payload = parts
    kind == 'n' ? "None" : payload
  end

  # The JSON/text form of marked keys: each marker string becomes the plain
  # string json.dumps writes, still quoted, exactly as a Python non-string
  # key is stringified on the wire and in a JSON dump. Serialized JSON
  # escapes the marker character, so the patterns carry the `\u0000` escape
  # text rather than the raw byte. A callback display dump passes "None" as
  # *none_text*: its profile encoder spells a None key str(None), not "null".
  def self.unquote_key_marker_json(text : String, none_text : String = "null") : String
    escaped = "\\u0000"
    return text unless text.includes?(escaped)
    text = text.gsub(/"\\u0000i:(-?(?:0|[1-9]\d*))"/) { "\"#{$1}\"" }
    text = text.gsub(/"\\u0000f:([^"\\]*)"/) { "\"#{$1}\"" }
    text = text.gsub(/"\\u0000b:(true|false)"/) { "\"#{$1}\"" }
    text.gsub(/"\\u0000n"/) { "\"#{none_text}\"" }
  end

  # Serialized JSON with both host markers resolved to the text real Python
  # writes: a wide integer bare (a Python int is unquoted JSON) and a
  # non-string dict key stringified. Every plugin/python wire and JSON dump
  # applies this, so a marked key can never reach a module as marker text.
  def self.wire_json(text : String, none_text : String = "null") : String
    unquote_key_marker_json(unquote_bigint_json(text), none_text)
  end

  # Non-finite floats (Infinity/-Infinity/NaN) cannot be written by
  # Crystal's JSON serializer ("Infinity not allowed in JSON"), yet a
  # whole-span Jinja expression like `{{ 1e308 * 10 }}` legitimately
  # evaluates to one and ansible prints it bare (and json.dumps accepts it
  # inside a container). The internal native-typed wire therefore encodes
  # each non-finite Float64 as a prefixed JSON string and restores it at
  # every decode site.
  NONFINITE_FLOAT_PREFIX = "\u{E000}nonfinite:"

  def self.encode_native_wire_json(value : JSON::Any) : String
    encode_nonfinite_wire_value(value).to_json
  end

  # The JSON a plugin process receives as its config. Non-finite floats
  # (a dotted `.inf` role default, for instance) cannot be written by
  # Crystal's JSON builder - ansible accepts them and keeps gathering
  # facts - so they ride the native-wire sentinel and plugins restore
  # them at their config boundary. Key markers are still unquoted to the
  # text Python's json.dumps writes.
  def self.plugin_config_json(config) : String
    unquote_key_marker_json(plugin_config_any(config).to_json)
  end

  # The same encoded tree, so a caller that injects a top-level key (the
  # unsafe-registry snapshot) can do it before the final serialization.
  def self.plugin_config_any(config) : JSON::Any
    encode_config_wire_value(config)
  end

  private def self.encode_config_wire_value(value : JSON::Any) : JSON::Any
    encode_nonfinite_wire_value(value)
  end

  private def self.encode_config_wire_value(value : Hash) : JSON::Any
    hash = Hash(String, JSON::Any).new(initial_capacity: value.size)
    value.each { |key, item| hash[key.to_s] = encode_config_wire_value(item) }
    JSON::Any.new(hash)
  end

  private def self.encode_config_wire_value(value : String | Int | Bool | Nil) : JSON::Any
    JSON::Any.new(value)
  end

  private def self.encode_nonfinite_wire_value(value : JSON::Any) : JSON::Any
    case raw = value.raw
    when Float64
      if raw.nan?
        JSON::Any.new("#{NONFINITE_FLOAT_PREFIX}NaN")
      elsif raw.infinite? == 1
        JSON::Any.new("#{NONFINITE_FLOAT_PREFIX}Infinity")
      elsif raw.infinite? == -1
        JSON::Any.new("#{NONFINITE_FLOAT_PREFIX}-Infinity")
      else
        value
      end
    when Array
      JSON::Any.new(raw.map { |item| encode_nonfinite_wire_value(item) })
    when Hash
      JSON::Any.new(raw.transform_values { |item| encode_nonfinite_wire_value(item) })
    else
      value
    end
  end

  def self.decode_native_wire_json(text : String) : JSON::Any
    restore_nonfinite_wire_value(JSON.parse(text))
  end

  # The same restore over an already-parsed tree: BigJson's parser runs
  # it after JSON.parse so a JSON text spelling the bare constants
  # Python's json.loads accepts (`NaN`, `Infinity`, `-Infinity` - how
  # json.dumps writes a non-finite float) yields real Float64 values,
  # exactly what an expression-evaluated non-finite produces.
  def self.restore_nonfinite_json(value : JSON::Any) : JSON::Any
    restore_nonfinite_wire_value(value)
  end

  private def self.restore_nonfinite_wire_value(value : JSON::Any) : JSON::Any
    case raw = value.raw
    when String
      return value unless raw.starts_with?(NONFINITE_FLOAT_PREFIX)
      case raw[NONFINITE_FLOAT_PREFIX.size..]
      when "Infinity"  then JSON::Any.new(Float64::INFINITY)
      when "-Infinity" then JSON::Any.new(-Float64::INFINITY)
      when "NaN"       then JSON::Any.new(Float64::NAN)
      else                  value
      end
    when Array
      JSON::Any.new(raw.map { |item| restore_nonfinite_wire_value(item) })
    when Hash
      JSON::Any.new(raw.transform_values { |item| restore_nonfinite_wire_value(item) })
    else
      value
    end
  end

  # Ordering comparison of two signed decimal integer strings of
  # arbitrary width (the payloads of BIGINT_SENTINEL_PREFIX-marked
  # values), for the comparison paths that must treat a marked value as
  # a real number. Sign first, then magnitude by length (a longer
  # magnitude is the larger number), then lexicographic on equal
  # lengths - exact, no Float64 rounding anywhere.
  def self.bigint_cmp(a : String, b : String) : Int32
    a_neg = a.starts_with?('-')
    b_neg = b.starts_with?('-')
    return -bigint_cmp(a[1..], b[1..]) if a_neg && b_neg
    return -1 if a_neg
    return 1 if b_neg
    a_mag = a
    b_mag = b
    return (a_mag.size <=> b_mag.size) || 0 if a_mag.size != b_mag.size
    a_mag <=> b_mag
  end
end
