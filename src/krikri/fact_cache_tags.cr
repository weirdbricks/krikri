require "json"
require "./param_sentinels"

module Krikri
  # The value encoding of ansible-core 2.21's cache-persistence interposer
  # (`ansible/_internal/_json/_profiles/_cache_persistence.py`), which is
  # what a jsonfile entry's `__payload__` string holds.
  #
  # The interposer dumps the fact mapping with a JSON encoder that keeps
  # Ansible's data tags, so most leaves are not the native JSON value but
  # a serialized tagged object:
  #
  #   {"value": 1, "tags": [{"path": ..., "line_num": .., "col_num": ..,
  #   "__ansible_type": "Origin"}], "__ansible_type": "_AnsibleTaggedInt"}
  #
  # Bools and None are not taggable in Ansible and stay bare. Every str
  # that went through templating (which is every str a `set_fact:` value
  # holds) carries `TrustedAsTemplate`; list/dict nodes carry their own
  # Origin tag and their members are serialized recursively. The executor
  # builds the Origins a set_fact value can carry (see its
  # #fact_cache_origins).
  #
  # Both the payload dump and its envelope dump use `json.dumps`' default
  # separators
  # (`", "`/`": "`) and `ensure_ascii=True`, so the bytes an entry is made
  # of are reproducible here too - for an empty entry the separator IS
  # the whole file (issue #2840), and for a non-empty one the tagged
  # encoding and the key order are (issue #2841).
  module FactCacheTags
    # A source position real's Origin tag names, 1-based, the same tuple
    # shape YamlSourceMap and FileVarOrigin already use.
    record Origin, path : String, line : Int32, column : Int32

    ORIGIN_TYPE = "Origin"

    STR_TYPE     = "_AnsibleTaggedStr"
    INT_TYPE     = "_AnsibleTaggedInt"
    FLOAT_TYPE   = "_AnsibleTaggedFloat"
    LIST_TYPE    = "_AnsibleTaggedList"
    TUPLE_TYPE   = "_AnsibleTaggedTuple"
    SET_TYPE     = "_AnsibleTaggedSet"
    DICT_TYPE    = "_AnsibleTaggedDict"
    BYTES_TYPE   = "_AnsibleTaggedBytes"
    TRUSTED_TYPE = "TrustedAsTemplate"

    # json.dumps(value, cls=cache_persistence.Encoder).
    def self.dumps(value : JSON::Any) : String
      String.build { |io| write_json(io, value) }
    end

    # Encodes *value* as the cache-persistence profile would: *origins*
    # holds the Origin of each node keyed by its path (the empty path for
    # the value itself, then one segment per dict key or list index). Every
    # string gets TrustedAsTemplate, matching the templated values a
    # cacheable set_fact hands the cache.
    def self.encode(value : JSON::Any, origins : Hash(Array(String), Origin) = Hash(Array(String), Origin).new, trusted : Bool = true) : JSON::Any
      encode_node(value, [] of String, origins, trusted)
    end

    # *trusted* applies to the value ITSELF only: real tags a templated
    # str with TrustedAsTemplate when the whole value is one literal or one
    # `{{ name }}` read, but not when an expression/concat/block tag built
    # it, while a container's members keep the tags of the values they came
    # from (which this engine treats as trusted).
    private def self.encode_node(value : JSON::Any, path : Array(String), origins : Hash(Array(String), Origin), trusted : Bool) : JSON::Any
      origin = origins[path]?
      case raw = value.raw
      when Nil, Bool
        # Not taggable in Ansible: a bool/None leaf stays the bare value.
        value
      when String
        if Krikri.bigint_digits(raw)
          # A wide Python int rides this engine as a marked string; the
          # payload stores bare digits and the tag makes it an int.
          tagged(INT_TYPE, value, origin, trusted: false)
        else
          tagged(STR_TYPE, value, origin, trusted: trusted)
        end
      when Int32, Int64
        tagged(INT_TYPE, value, origin, trusted: false)
      when Float32, Float64
        tagged(FLOAT_TYPE, value, origin, trusted: false)
      when Array
        members = raw.map_with_index do |member, index|
          encode_node(member, path + [index.to_s], origins, true)
        end
        tagged(LIST_TYPE, JSON::Any.new(members), origin, trusted: false)
      when Hash
        members = Hash(String, JSON::Any).new
        raw.each { |key, member| members[key] = encode_node(member, path + [key], origins, true) }
        tagged(DICT_TYPE, JSON::Any.new(members), origin, trusted: false)
      else
        value
      end
    end

    private def self.tagged(type : String, value : JSON::Any, origin : Origin?, trusted : Bool) : JSON::Any
      tags = [] of JSON::Any
      if origin
        tag = Hash(String, JSON::Any).new
        tag["path"] = JSON::Any.new(origin.path)
        tag["line_num"] = JSON::Any.new(origin.line.to_i64)
        tag["col_num"] = JSON::Any.new(origin.column.to_i64)
        tag["__ansible_type"] = JSON::Any.new(ORIGIN_TYPE)
        tags << JSON::Any.new(tag)
      end
      tags << JSON::Any.new({"__ansible_type" => JSON::Any.new(TRUSTED_TYPE)}) if trusted
      serialized = Hash(String, JSON::Any).new
      serialized["value"] = value
      serialized["tags"] = JSON::Any.new(tags)
      serialized["__ansible_type"] = JSON::Any.new(type)
      JSON::Any.new(serialized)
    end

    # Undoes the serialization for a value read back from a cache entry:
    # a tagged node collapses to its native value, recursively, so a warm
    # entry written by real ansible resolves to `1` rather than to a
    # `{"value": ...}` dict. An unknown `__ansible_type` (a type this
    # engine has no native form for, e.g. a serialized datetime) is left
    # as it is - it is real's data, not ours to mangle.
    def self.decode(value : JSON::Any) : JSON::Any
      case raw = value.raw
      when Array
        JSON::Any.new(raw.map { |member| decode(member) })
      when Hash
        if serialized = raw["__ansible_type"]?.try(&.as_s?)
          if native = decode_serialized(raw, serialized)
            return native
          end
          return value
        end
        decoded = Hash(String, JSON::Any).new
        raw.each { |key, member| decoded[key] = decode(member) }
        JSON::Any.new(decoded)
      else
        value
      end
    end

    # The native value a serialized tagged object carries, or nil when the
    # type is not one this engine can undo. Only the tag-carrying wrappers
    # have a `value` member; AnsibleSerializableDate & co. keep their data
    # under type-specific keys and are left alone.
    private def self.decode_serialized(raw : Hash(String, JSON::Any), type : String) : JSON::Any?
      case type
      when STR_TYPE, INT_TYPE, FLOAT_TYPE, LIST_TYPE, TUPLE_TYPE, SET_TYPE, DICT_TYPE, BYTES_TYPE
        if inner = raw["value"]?
          decode(inner)
        end
      end
    end

    private def self.write_json(io : IO, value : JSON::Any) : Nil
      case raw = value.raw
      when Nil
        io << "null"
      when Bool
        io << (raw ? "true" : "false")
      when Int32, Int64, Float32, Float64
        io << raw
      when String
        # A wide int rides as a marked string and must land bare, exactly
        # as Krikri.wire_json does for every other JSON dump.
        if digits = Krikri.bigint_digits(raw)
          io << digits
        else
          write_json_string(io, raw)
        end
      when Array
        write_json_array(io, raw)
      when Hash
        write_json_object(io, raw)
      else
        value.to_json(io)
      end
    end

    private def self.write_json_array(io : IO, items : Array(JSON::Any)) : Nil
      io << '['
      items.each_with_index do |member, index|
        io << ", " if index > 0
        write_json(io, member)
      end
      io << ']'
    end

    private def self.write_json_object(io : IO, entries : Hash(String, JSON::Any)) : Nil
      io << '{'
      first = true
      entries.each do |key, member|
        io << ", " unless first
        first = false
        write_json_string(io, python_key_text(key))
        io << ": "
        write_json(io, member)
      end
      io << '}'
    end

    # A Python dict's non-string key is carried as a marked string (see
    # Krikri.key_marker_parts); json.dumps writes its string form.
    private def self.python_key_text(key : String) : String
      parts = Krikri.key_marker_parts(key)
      return key unless parts
      kind, payload = parts
      kind == 'n' ? "null" : payload
    end

    # json.dumps' ensure_ascii escaping: printable ASCII passes through,
    # the two structural characters escape, the short control escapes are
    # used where Python uses them and everything else becomes \uXXXX
    # (lowercase hex; non-BMP via a surrogate pair).
    private def self.write_json_string(io : IO, text : String) : Nil
      io << '"'
      text.each_char do |char|
        case char
        when '"'  then io << "\\\""
        when '\\' then io << "\\\\"
        when '\n' then io << "\\n"
        when '\r' then io << "\\r"
        when '\t' then io << "\\t"
        when '\b' then io << "\\b"
        when '\f' then io << "\\f"
        else
          code = char.ord
          if code >= 0x20 && code <= 0x7e
            io << char
          elsif code <= 0xffff
            io << "\\u" << code.to_s(16).rjust(4, '0')
          else
            # json.dumps splits a non-BMP code point into a UTF-16
            # surrogate pair, one \u escape each.
            code -= 0x10000
            high = 0xd800 + (code >> 10)
            low = 0xdc00 + (code & 0x3ff)
            io << "\\u" << high.to_s(16).rjust(4, '0')
            io << "\\u" << low.to_s(16).rjust(4, '0')
          end
        end
      end
      io << '"'
    end
  end
end
