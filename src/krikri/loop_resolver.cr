require "json"
require "./lookup_plugins"

module Krikri
  # LoopResolver - Turns Ansible's various with_* loop sources into a flat,
  # order-preserving Array(JSON::Any) of loop items ready to assign to `item`.
  #
  # with_fileglob is deliberately NOT handled here: it needs the runtime
  # variable context (to substitute {{ vars }} in the pattern) and the
  # filesystem, so it is resolved by TaskExecutor at execution time instead
  # of by the parser.
  module LoopResolver
    # with_dict: {a: 1, b: 2} -> [{"key" => "a", "value" => 1}, {"key" => "b", "value" => 2}]
    # Access in a task via item.key / item.value.
    def self.with_dict(hash : Hash(String, JSON::Any)) : Array(JSON::Any)
      hash.map do |key, value|
        JSON::Any.new({"key" => JSON::Any.new(key), "value" => value})
      end
    end

    # The element list ONE with_nested:/with_together: term contributes:
    # a list term contributes its own elements, a STRING term contributes
    # one element per CHARACTER (Ansible's nested/together lookups
    # iterate each term directly as a sequence, live-verified against
    # ansible-core 2.19.11: `with_nested: [cd, [1]]` yields [c,1] then
    # [d,1], `with_together: [cd, [1]]` yields [c,1] then [d,None]), and
    # any other scalar contributes itself once. Non-string scalars are a
    # deliberate divergence: real hard-fails them ("'_AnsibleTaggedInt'
    # object is not iterable"), kept here as a one-element list.
    def self.source_term_elements(value : JSON::Any) : Array(JSON::Any)
      if list = value.as_a?
        list
      elsif str = value.as_s?
        str.chars.map { |char| JSON::Any.new(char.to_s) }
      else
        [value]
      end
    end

    # with_nested: [[a, b], [x, y]] -> [[a,x], [a,y], [b,x], [b,y]]
    # The first list varies slowest (outermost loop), matching Ansible.
    # Access in a task via item[0], item[1], ...
    def self.with_nested(lists : Array(Array(JSON::Any))) : Array(JSON::Any)
      combos = lists.reduce([[] of JSON::Any]) do |acc, list|
        acc.flat_map { |combo| list.map { |item| combo + [item] } }
      end
      combos.map { |combo| JSON::Any.new(combo) }
    end

    # with_together: [[a, b], [x, y]] -> [[a,x], [b,y]]
    # Ansible zips the sources elementwise (itertools.zip_longest),
    # padding every shorter list with None, so the row count is the LONGEST
    # source's size - unlike with_nested's cartesian product above. Access
    # in a task via item[0], item[1], ... (round 700096/820006,
    # manala.accounts).
    def self.with_together(lists : Array(Array(JSON::Any))) : Array(JSON::Any)
      size = lists.max_of?(&.size) || 0
      (0...size).map { |i| JSON::Any.new(lists.map { |list| list[i]? || JSON::Any.new(nil) }) }
    end

    # with_community.general.flattened: flattens a set of per-source lists
    # into one flat list of items, in order - this module's own copy was
    # dead code (never called from anywhere - grep for `LoopResolver.
    # with_flattened` before assuming otherwise), and confusingly *looked*
    # correct despite that. The real, actually-wired-up implementation
    # lives in TaskExecutor#resolve_loop_flattened, which needs the
    # runtime variable context to template each raw source string first
    # (this module's other with_* methods all operate post-templating,
    # already-resolved JSON::Any sources - with_flattened's own sources
    # are usually a mix of literal strings and exactly one `{{ var }}`
    # reference, so templating can't happen at parse time the way the
    # others above do).
    #
    # with_subelements(list, subelement_key) - for each dict in *list*,
    # yield [parent_dict, subelement] pairs for every element of that
    # dict's subelement_key list. Access in a task via item[0] (the parent
    # dict) and item[1] (the subelement). dev-sec os_hardening uses it to
    # iterate the stdout_lines each of several shell/find results.
    # The parent handed to the task is a COPY with the subelement_key
    # REMOVED, matching ansible-core's subelements lookup
    # (live-verified against 2.19.11: `msg="{{ item.0 | to_json }}"` over
    # {"name": "s1", "kids": [...]} prints {"name": "s1"} - keeping the
    # key exposed the whole raw list through item.0 where Ansible
    # never shows it).
    def self.with_subelements(list : Array(JSON::Any), subelement : String) : Array(JSON::Any)
      result = [] of JSON::Any
      list.each do |entry|
        unless entry.raw.is_a?(Hash)
          result << entry
          next
        end
        parent = entry.as_h.dup
        parent.delete(subelement)
        sub_list = entry.as_h[subelement]?.try(&.as_a?) || [] of JSON::Any
        sub_list.each do |sub|
          result << JSON::Any.new([JSON::Any.new(parent), sub])
        end
      end
      result
    end

    # with_indexed_items: [x, y] -> [[0, x], [1, y]] - Python's
    # enumerate(), so the index is an INT, not a string (live-verified
    # against ansible-core 2.19.11: debug shows `item=[0, 'x']`, and
    # arithmetic on item[0] works).
    # Access in a task via item[0] (index) and item[1] (value).
    def self.with_indexed_items(items : Array(JSON::Any)) : Array(JSON::Any)
      items.map_with_index do |item, index|
        JSON::Any.new([JSON::Any.new(index.to_i64), item])
      end
    end

    # with_sequence: Ansible-style numeric ranges.
    # Accepts the sequence lookup plugin's shortcut form ("5", "2-10/2",
    # "4:host%02d") or space-separated key=value pairs (start=1 end=10
    # stride=2 format=host%02d). Defaults: start=1, stride=1, format="%d".
    #
    # The loop source is a query() over the sequence lookup, so it runs that
    # plugin's same sanity_check instead of inventing values real refuses. In
    # particular a descending range is NOT walked backwards on its own: real
    # fails it unless the caller makes the stride negative (issue #2798, the
    # loop-source half of the rule #2756 added to the lookup itself).
    def self.with_sequence(spec : String) : Array(JSON::Any)
      if message = sequence_spec_error(spec)
        raise SequenceSpecError.new(message)
      end

      start, stride, count, finish, format = sequence_params(spec)
      # sanity_check treats a zero stride as an empty result, never an error.
      return [] of JSON::Any if stride == 0
      total = LookupPlugins.sequence_total(start, stride, count, finish) || 0

      (0...total).map do |i|
        value = start + i * stride
        JSON::Any.new(format ? ((format % value) rescue value.to_s) : value.to_s)
      end
    end

    # The spec is not a sequence real ansible would generate; the caller
    # reports it through the loop-lookup failure channel, so the message is
    # the sequence plugin's own sanity_check wording.
    class SequenceSpecError < Exception
    end

    # The sequence plugin's sanity_check refusal for *spec*, or nil when it
    # is a range real generates (possibly an empty one: count=0/stride=0).
    def self.sequence_spec_error(spec : String) : String?
      start, stride, count, finish, format = sequence_params(spec)
      LookupPlugins.sequence_sanity_error(start, stride, count, finish, format)
    end

    # The plugin's option values with its own defaults, parsed from either the
    # shortcut form or the key=value form.
    private def self.sequence_params(spec : String) : {Int32, Int32, Int32?, Int32?, String?}
      opts = LookupPlugins.sequence_options(spec.strip.split(/\s+/))
      start = opts["start"]?.try(&.to_i) || 1
      stride = opts["stride"]?.try(&.to_i) || 1
      count = opts["count"]?.try(&.to_i)
      finish = opts["end"]?.try(&.to_i)
      format = opts["format"]?
      {start, stride, count, finish, format}
    end
  end
end
