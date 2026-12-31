require "../minitest_helper"
require "../../src/krikri/loop_resolver"

private def s(str : String) : JSON::Any
  JSON::Any.new(str)
end

describe Krikri::LoopResolver do
  describe ".with_dict" do
    it "turns a hash into key/value item objects" do
      hash = {"a" => s("1"), "b" => s("2")}
      items = Krikri::LoopResolver.with_dict(hash)

      items.size.must_equal(2)
      items.map(&.["key"].as_s).must_equal(["a", "b"])
      items.map(&.["value"].as_s).must_equal(["1", "2"])
    end

    it "registers each key as mapping-key provenance (issue #3786)" do
      # Distinctive texts: the mark set is process-global and minitest
      # randomizes order, so no test may rely on another's marks.
      Krikri::LoopResolver.with_dict({"{{ krikri-test-3786-key }}" => s("1")})

      Krikri::LoopItemKeys.item_key_marked?("key", "{{ krikri-test-3786-key }}").must_equal(true)
      Krikri::LoopItemKeys.item_key_marked?("value", "{{ krikri-test-3786-key }}").must_equal(false)
    end
  end

  describe ".with_nested" do
    it "computes the cartesian product with the first list varying slowest" do
      items = Krikri::LoopResolver.with_nested([[s("a"), s("b")], [s("x"), s("y")]])

      items.map(&.as_a.map(&.as_s)).must_equal([
        ["a", "x"], ["a", "y"], ["b", "x"], ["b", "y"],
      ])
    end

    it "handles a single list (degenerate case)" do
      items = Krikri::LoopResolver.with_nested([[s("a"), s("b")]])
      items.map(&.as_a.map(&.as_s)).must_equal([["a"], ["b"]])
    end
  end

  describe ".source_terms" do
    it "splits a list source into its elements" do
      list = JSON::Any.new([s("a"), s("b")])
      Krikri::LoopResolver.source_terms(list).must_equal([s("a"), s("b")])
    end

    it "keeps a mapping source as one term" do
      # ansible's listify_lookup_plugin_terms passes a list through but wraps
      # every other value as a single lookup term, so a mapping source is one
      # term (whose keys are then iterated), never one term per key.
      hash = JSON::Any.new({"a" => s("1"), "b" => s("2")})
      Krikri::LoopResolver.source_terms(hash).must_equal([hash])
    end
  end

  describe ".source_term_elements" do
    it "splits a string term into one element per character" do
      # Ansible's nested/together lookups iterate each term directly
      # as a sequence, so a literal string term is itself a sequence
      # (live-verified against ansible-core 2.19.11: `with_nested: [cd,
      # [1]]` yields [c,1] then [d,1]).
      terms = Krikri::LoopResolver.source_term_elements(s("cd"))
      terms.map(&.as_s).must_equal(["c", "d"])
    end

    it "returns a list term's own elements unchanged" do
      list = JSON::Any.new([s("a"), s("b")])
      Krikri::LoopResolver.source_term_elements(list).must_equal([s("a"), s("b")])
    end

    it "splits a mapping term into its keys" do
      # Python iterates a dict's keys, so a mapping term contributes one
      # element per key, in declaration order (live-verified against
      # ansible-core 2.21.6: `with_together: [{p: 1, q: 2}, [x]]` yields
      # ['p', 'x'] then ['q', None]).
      hash = JSON::Any.new({"p" => JSON::Any.new(1_i64), "q" => JSON::Any.new(2_i64)})
      Krikri::LoopResolver.source_term_elements(hash).map(&.as_s).must_equal(["p", "q"])
    end

    it "contributes no elements for an empty mapping term" do
      # fourforbusiness.mysql-prepare-db defaults its dump vars to `{ }`, so
      # zip_longest pads that column with None (issue #2884).
      Krikri::LoopResolver.source_term_elements(JSON::Any.new({} of String => JSON::Any)).must_be_empty
    end

    it "wraps a non-string scalar term as a single element" do
      terms = Krikri::LoopResolver.source_term_elements(JSON::Any.new(5_i64))
      terms.size.must_equal(1)
      terms.first.raw.must_equal(5_i64)
    end
  end

  describe ".with_together" do
    it "zips lists elementwise with the first list's elements first" do
      items = Krikri::LoopResolver.with_together([[s("a"), s("b")], [s("x"), s("y")]])

      items.map(&.as_a.map(&.as_s)).must_equal([
        ["a", "x"], ["b", "y"],
      ])
    end

    it "null-pads shorter lists (Ansible's zip_longest semantics)" do
      # Ansible's with_together: runs itertools.zip_longest over the
      # sources, padding every shorter list with None - a with_together:
      # over a 3-element and a 2-element list must still iterate 3 times,
      # with item.1 null (not the empty/undefined sentinel) on the third.
      items = Krikri::LoopResolver.with_together([[s("a"), s("b"), s("c")], [s("x")]])

      items.size.must_equal(3)
      items[2].as_a.size.must_equal(2)
      items[2].as_a[0].as_s.must_equal("c")
      items[2].as_a[1].raw.nil?.must_equal(true)
    end

    it "yields zero items when all lists are empty" do
      items = Krikri::LoopResolver.with_together([[] of JSON::Any, [] of JSON::Any])
      items.size.must_equal(0)
    end
  end

  describe ".with_indexed_items" do
    # Ansible's with_indexed_items is Python's enumerate(): the
    # index is an INT, not a string (live-verified vs ansible-core
    # 2.19.11: debug shows `item=[0, 'x']` and `item[0] + 1` arithmetic
    # works).
    it "pairs each item with its integer index" do
      items = Krikri::LoopResolver.with_indexed_items([s("x"), s("y"), s("z")])

      items.map(&.as_a.map(&.raw)).must_equal([
        [0, "x"], [1, "y"], [2, "z"],
      ])
    end
  end

  describe ".with_sequence" do
    it "expands a bare count into 1..n" do
      values = Krikri::LoopResolver.with_sequence("5").map(&.as_s)
      values.must_equal(["1", "2", "3", "4", "5"])
    end

    it "honors the shortcut range form" do
      values = Krikri::LoopResolver.with_sequence("2-10/2").map(&.as_s)
      values.must_equal(["2", "4", "6", "8", "10"])
    end

    it "honors the shortcut count with a format" do
      values = Krikri::LoopResolver.with_sequence("4:host%02d").map(&.as_s)
      values.must_equal(["host01", "host02", "host03", "host04"])
    end

    it "honors start= and end=" do
      values = Krikri::LoopResolver.with_sequence("start=2 end=6").map(&.as_s)
      values.must_equal(["2", "3", "4", "5", "6"])
    end

    it "honors stride=" do
      values = Krikri::LoopResolver.with_sequence("start=0 end=10 stride=5").map(&.as_s)
      values.must_equal(["0", "5", "10"])
    end

    it "honors count= as an alternative to end=" do
      values = Krikri::LoopResolver.with_sequence("start=1 count=3 stride=2").map(&.as_s)
      values.must_equal(["1", "3", "5"])
    end

    it "keeps real's extra item when count= runs on a negative stride" do
      # sanity_check turns count into `start + count * stride - 1` and the
      # generator then walks past that end by one, so real prints five
      # items for count=3 stride=-1 (live-verified vs 2.21.6).
      values = Krikri::LoopResolver.with_sequence("count=3 stride=-1").map(&.as_s)
      values.must_equal(["1", "0", "-1", "-2", "-3"])
    end

    it "refuses a descending range without a negative stride" do
      ex = assert_raises(Krikri::LookupPlugins::SequenceSpecError) do
        Krikri::LoopResolver.with_sequence("start=3 end=1")
      end
      ex.message.must_equal("to count backwards make stride negative")
    end

    it "reads a leading-zero number as decimal" do
      values = Krikri::LoopResolver.with_sequence("010-012").map(&.as_s)
      values.must_equal(["10", "11", "12"])
    end

    it "refuses the documented but rejected hex shortcut" do
      ex = assert_raises(Krikri::LookupPlugins::SequenceSpecError) do
        Krikri::LoopResolver.with_sequence("0x10")
      end
      ex.message.must_equal(
        "Config 'end' for 'sequence' lookup plugin from 'Direct' has an invalid value: " \
        "Invalid value provided for 'integer': '0x10'")
    end

    it "refuses a negative number in the shortcut form" do
      ex = assert_raises(Krikri::LookupPlugins::SequenceSpecError) do
        Krikri::LoopResolver.with_sequence("-3--1")
      end
      ex.message.must_equal("unrecognized arguments to with_sequence: ['_raw_params']")
    end

    it "refuses a forward range with a negative stride" do
      assert_raises_message(Krikri::LookupPlugins::SequenceSpecError, "to count forward don't make stride negative") do
        Krikri::LoopResolver.with_sequence("start=1 end=3 stride=-1")
      end
    end

    it "refuses count= together with end=" do
      assert_raises_message(Krikri::LookupPlugins::SequenceSpecError, "can't specify both count and end in with_sequence") do
        Krikri::LoopResolver.with_sequence("count=3 end=5")
      end
    end

    it "honors the shortcut form [start-]end[/stride]" do
      values = Krikri::LoopResolver.with_sequence("2-10/2").map(&.as_s)
      values.must_equal(["2", "4", "6", "8", "10"])
    end

    it "honors the shortcut form's :format suffix" do
      values = Krikri::LoopResolver.with_sequence("4:host%02d").map(&.as_s)
      values.must_equal(["host01", "host02", "host03", "host04"])
    end

    it "applies a custom format string" do
      values = Krikri::LoopResolver.with_sequence("start=1 end=3 format=host%02d").map(&.as_s)
      values.must_equal(["host01", "host02", "host03"])
    end
  end

  describe ".sequence_term_type_name" do
    it "reports a YAML-sourced number with its datatag" do
      Krikri::LoopResolver.sequence_term_type_name(JSON::Any.new(5_i64)).must_equal("_AnsibleTaggedInt")
      Krikri::LoopResolver.sequence_term_type_name(JSON::Any.new(1.5)).must_equal("_AnsibleTaggedFloat")
    end

    it "reports a number the template expression wrote as a plain builtin" do
      # `with_sequence: "{{ [1, 2] }}"`: the Jinja literal never passed
      # through the YAML loader, so real names plain int/float (issue #2810).
      Krikri::LoopResolver.sequence_term_type_name(JSON::Any.new(5_i64), plain_number: true).must_equal("int")
      Krikri::LoopResolver.sequence_term_type_name(JSON::Any.new(1.5), plain_number: true).must_equal("float")
    end

    it "leaves bools and containers untagged" do
      Krikri::LoopResolver.sequence_term_type_name(JSON::Any.new(true), plain_number: true).must_equal("bool")
      Krikri::LoopResolver.sequence_term_type_name(
        JSON::Any.new([JSON::Any.new(1_i64)]), plain_number: true).must_equal("_AnsibleLazyTemplateList")
      Krikri::LoopResolver.sequence_term_type_name(
        JSON::Any.new({"a" => JSON::Any.new(1_i64)}), plain_number: true).must_equal("_AnsibleLazyTemplateDict")
    end
  end
end

# Top-level (not nested in the LoopResolver describe): minitest's nested
# describe would inherit a spec class name this file's structure does not
# define. Distinctive mark texts keep the order-randomized suite clean.
describe Krikri::LoopItemKeys do
  it "keeps the key field's name part of the mark" do
    key = "{{ krikri-test-3786-field }}"
    Krikri::LoopItemKeys.mark_item_key("k", key)

    Krikri::LoopItemKeys.item_key_marked?("key", key).must_equal(false)
    Krikri::LoopItemKeys.item_key_marked?("k", key).must_equal(true)
  end

  it "scopes marks to one loop pipeline window" do
    key = "{{ krikri-test-3786-scoped }}"

    Krikri::LoopItemKeys.with_item_key_marks do
      Krikri::LoopItemKeys.item_key_marked?("key", key).must_equal(false)
      Krikri::LoopResolver.with_dict({key => s("1")})
      Krikri::LoopItemKeys.item_key_marked?("key", key).must_equal(true)
    end

    # The window closed with the pipeline: the mark placed inside it is
    # gone, so a later task's literal loop items can never inherit it.
    Krikri::LoopItemKeys.item_key_marked?("key", key).must_equal(false)
  end
end
