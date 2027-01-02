require "krikri-jinja/krikri_jinja"

module Krikri
  # CPython 3.13 adds " Did you mean 'X'?" to an unexpected-keyword TypeError
  # when a callee's parameter name is close enough (Python/suggestions.c,
  # _Py_CalculateSuggestions). ansible surfaces that raw TypeError as the
  # filter/test plugin failure, so the validators reproducing Python's call
  # binding need the same suffix.
  module PythonKeywordSuggestion
    extend self

    MOVE_COST       =  2
    CASE_COST       =  1
    MAX_STRING_SIZE = 40

    def unexpected_keyword(function : String, keyword : String, parameters : Array(String)) : String
      "#{function}() #{keyword_detail(keyword, parameters)}"
    end

    def keyword_detail(keyword : String, parameters : Array(String)) : String
      detail = "got an unexpected keyword argument '#{keyword}'"
      if suggestion = closest(keyword, parameters)
        "#{detail}. Did you mean '#{suggestion}'?"
      else
        detail
      end
    end

    def closest(keyword : String, parameters : Array(String)) : String?
      name = keyword.to_slice
      suggestion : String? = nil
      best = Int32::MAX
      parameters.each do |param|
        next if param == keyword
        item = param.to_slice
        next if name.size > MAX_STRING_SIZE || item.size > MAX_STRING_SIZE
        max_distance = (name.size + item.size + 3) * MOVE_COST // 6
        max_distance = {max_distance, best - 1}.min
        distance = levenshtein(name, item)
        next if distance > max_distance
        if suggestion.nil? || distance < best
          suggestion = param
          best = distance
        end
      end
      suggestion
    end

    private def self.substitution_cost(a : UInt8, b : UInt8) : Int32
      ai = a.to_i32
      bi = b.to_i32
      return MOVE_COST if (ai & 31) != (bi & 31)
      return 0 if ai == bi
      ai += 32 if ai >= 'A'.ord && ai <= 'Z'.ord
      bi += 32 if bi >= 'A'.ord && bi <= 'Z'.ord
      ai == bi ? CASE_COST : MOVE_COST
    end

    private def self.levenshtein(a : Bytes, b : Bytes) : Int32
      return b.size * MOVE_COST if a.empty?
      return a.size * MOVE_COST if b.empty?
      previous = Array(Int32).new(b.size + 1) { |j| j * MOVE_COST }
      current = Array(Int32).new(b.size + 1, 0)
      a.each_with_index do |byte_a, row|
        current[0] = (row + 1) * MOVE_COST
        b.each_with_index do |byte_b, column|
          substitute = previous[column] + substitution_cost(byte_a, byte_b)
          delete_a = previous[column + 1] + MOVE_COST
          delete_b = current[column] + MOVE_COST
          current[column + 1] = {substitute, delete_a, delete_b}.min
        end
        previous, current = current, previous
      end
      previous[b.size]
    end
  end
end

module KrikriJinja
  module ArgValidation
    # Python parameter names behind FILTER_SIGS/TEST_SIGS, in signature order,
    # for CPython's keyword suggestion. Signature keeps only the accepted
    # keyword names, not the implicit leading parameters (environment, s, ...).
    PARAMETER_NAMES = {
      "do_attr"           => ["environment", "obj", "name"],
      "do_batch"          => ["value", "linecount", "fill_with"],
      "do_capitalize"     => ["s"],
      "do_center"         => ["value", "width"],
      "do_default"        => ["value", "default_value", "boolean"],
      "do_dictsort"       => ["value", "case_sensitive", "by", "reverse"],
      "do_filesizeformat" => ["value", "binary"],
      "do_float"          => ["value", "default"],
      "do_forceescape"    => ["value"],
      "do_indent"         => ["s", "width", "first", "blank"],
      "do_int"            => ["value", "default", "base"],
      "do_items"          => ["value"],
      "do_last"           => ["environment", "seq"],
      "do_lower"          => ["s"],
      "do_mark_safe"      => ["value"],
      "do_max"            => ["environment", "value", "case_sensitive", "attribute"],
      "do_min"            => ["environment", "value", "case_sensitive", "attribute"],
      "do_pprint"         => ["value"],
      "do_replace"        => ["eval_ctx", "s", "old", "new", "count"],
      "do_reverse"        => ["value"],
      "do_round"          => ["value", "precision", "method"],
      "do_sort"           => ["environment", "value", "reverse", "case_sensitive", "attribute"],
      "do_striptags"      => ["value"],
      "do_title"          => ["s"],
      "do_tojson"         => ["eval_ctx", "value", "indent"],
      "do_trim"           => ["value", "chars"],
      "do_truncate"       => ["env", "s", "length", "killwords", "end", "leeway"],
      "do_upper"          => ["s"],
      "do_urlencode"      => ["value"],
      "do_urlize"         => ["eval_ctx", "value", "trim_url_limit", "nofollow", "target", "rel", "extra_schemes"],
      "do_wordcount"      => ["s"],
      "do_wordwrap"       => ["environment", "s", "width", "break_long_words", "wrapstring", "break_on_hyphens"],
      "do_xmlattr"        => ["eval_ctx", "d", "autospace"],
      "sync_do_first"     => ["environment", "seq"],
      "sync_do_groupby"   => ["environment", "value", "attribute", "default", "case_sensitive"],
      "sync_do_join"      => ["eval_ctx", "value", "d", "attribute"],
      "sync_do_list"      => ["value"],
      "sync_do_slice"     => ["value", "slices", "fill_with"],
      "sync_do_sum"       => ["environment", "iterable", "attribute", "start"],
      "sync_do_unique"    => ["environment", "value", "case_sensitive", "attribute"],
      "test_boolean"      => ["value"],
      "test_defined"      => ["value"],
      "test_divisibleby"  => ["value", "num"],
      "test_escaped"      => ["value"],
      "test_even"         => ["value"],
      "test_false"        => ["value"],
      "test_filter"       => ["env", "value"],
      "test_float"        => ["value"],
      "test_in"           => ["value", "seq"],
      "test_integer"      => ["value"],
      "test_iterable"     => ["value"],
      "test_lower"        => ["value"],
      "test_mapping"      => ["value"],
      "test_none"         => ["value"],
      "test_number"       => ["value"],
      "test_odd"          => ["value"],
      "test_sameas"       => ["value", "other"],
      "test_sequence"     => ["value"],
      "test_string"       => ["value"],
      "test_test"         => ["env", "value"],
      "test_true"         => ["value"],
      "test_undefined"    => ["value"],
      "test_upper"        => ["value"],
    } of String => Array(String)

    def self.error_for(sig : Signature, arg_count : Int32, kwargs_keys : Enumerable(String)) : String?
      message = previous_def
      return message if message.nil?
      match = message.match(/\A([A-Za-z_][A-Za-z0-9_.]*)\(\) got an unexpected keyword argument '([^']*)'\z/)
      return message unless match
      if params = PARAMETER_NAMES[match[1]]?
        if suggestion = Krikri::PythonKeywordSuggestion.closest(match[2], params)
          return "#{message}. Did you mean '#{suggestion}'?"
        end
      end
      message
    end
  end
end
