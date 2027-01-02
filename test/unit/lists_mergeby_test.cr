require "../minitest_helper"
require "../support/jinja_render_helper"
require "../../src/krikri/variable_substitutor/filter_engine"
require "../../src/krikri/variable_substitutor/expression_evaluator"
require "../../src/krikri/variable_substitutor/jinja_renderer"

private def engine : Krikri::VariableSubstitutor::FilterEngine
  Krikri::VariableSubstitutor::FilterEngine.new
end

private def j(json : String) : JSON::Any
  JSON.parse(json)
end

describe "Krikri::VariableSubstitutor::FilterEngine (lists_mergeby_test.cr)" do
  describe "lists_mergeby" do
    it "merges two lists of dicts by a shared key, later list winning on collisions" do
      value = j(%([{"name": "a", "port": 1}, {"name": "b", "port": 2}]))
      result = engine.apply(value, %(lists_mergeby([{"name": "a", "host": "x"}], "name")))
      result.as_a.size.must_equal(2)
      # Upstream ends with sorted(d.values(), key=itemgetter(index)); a,b
      # happens to be both sorted and first-seen here.
      result.as_a[0].as_h["name"].as_s.must_equal("a")
      result.as_a[0].as_h["port"].as_i.must_equal(1)
      result.as_a[0].as_h["host"].as_s.must_equal("x")
      result.as_a[1].as_h["port"].as_i.must_equal(2)
    end

    it "accepts three or more lists (varargs before the merge key)" do
      value = j(%([{"k": "a", "v": 1}]))
      result = engine.apply(value, %(lists_mergeby([{"k": "b", "v": 2}], [{"k": "a", "extra": true}, {"k": "b", "extra": true}], "k")))
      result.as_a.size.must_equal(2)
      result.as_a[0].as_h["extra"].as_bool.must_equal(true)
      result.as_a[1].as_h["extra"].as_bool.must_equal(true)
    end

    it "works with the collection-qualified community.general.lists_mergeby spelling" do
      value = j(%([{"name": "x", "state": 1}]))
      result = engine.apply(value, %(community.general.lists_mergeby([{"name": "x", "state": 2}], "name")))
      result.as_a[0].as_h["state"].as_i.must_equal(2)
    end

    it "rejects the nonexistent list_mergeby spelling (bare and FQCN)" do
      value = j(%([{"name": "x", "n": 1}]))
      assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError,
        "No filter named 'list_mergeby'.") do
        engine.apply(value, %(list_mergeby([{"name": "x", "m": 2}], "name")))
      end
      assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError,
        "No filter named 'community.general.list_mergeby'.") do
        engine.apply(value, %(community.general.list_mergeby([{"name": "x", "m": 2}], "name")))
      end
    end

    it "leaves the alias unregistered on the krikri-jinja engine" do
      KrikriJinja.default_known_filter?("list_mergeby").must_equal(false)
      KrikriJinja.default_known_filter?("community.general.list_mergeby").must_equal(false)
      renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
      assert_raises_message(KrikriJinja::TemplateError,
        "No filter named 'list_mergeby'.") do
        renderer.render!(%({{ [{'name':'a'}] | list_mergeby([{'name':'a'}], 'name') }}))
      end
    end

    it "rejects an unknown keyword argument with community.general's own wording" do
      value = j(%([{"name": "a"}]))
      assert_raises_message(KrikriJinja::TemplateError,
        "The filter plugin 'community.general.lists_mergeby' failed: " \
        "'recursive' and 'list_merge' are the only valid keyword arguments.") do
        engine.apply(value, %(lists_mergeby([{"name": "a"}], "name", bogus=1)))
      end
    end

    it "rejects an unknown keyword argument under the community.general spelling" do
      value = j(%([{"name": "a"}]))
      assert_raises_message(KrikriJinja::TemplateError,
        "The filter plugin 'community.general.lists_mergeby' failed: " \
        "'recursive' and 'list_merge' are the only valid keyword arguments.") do
        engine.apply(value, %(community.general.lists_mergeby([{"name": "a"}], "name", bogus=1)))
      end
    end

    it "checks keywords before the merge key, as the plugin's own order does" do
      value = j(%([{"name": "a"}]))
      assert_raises_message(KrikriJinja::TemplateError,
        "The filter plugin 'community.general.lists_mergeby' failed: " \
        "'recursive' and 'list_merge' are the only valid keyword arguments.") do
        engine.apply(value, %(lists_mergeby(bogus=1)))
      end
    end

    it "rejects an unknown keyword argument on the krikri-jinja renderer path" do
      renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
      assert_raises_message(KrikriJinja::TemplateError,
        "The filter plugin 'community.general.lists_mergeby' failed: " \
        "'recursive' and 'list_merge' are the only valid keyword arguments.") do
        renderer.render!(%({{ [{'name':'a'}] | community.general.lists_mergeby([{'name':'a'}], 'name', bogus=1) }}))
      end
    end

    # community.general's single-term form: the piped value with no
    # further list argument is itself a LIST OF LISTS (real
    # lists_mergeby.py: `len(terms) == 1` takes terms[0] whole, then
    # flattens one level). claranet.mariadb's
    # `[mariadb_users, _mariadb_hosts_patch | d([])] |
    # community.general.lists_mergeby('name', ...)` is exactly that
    # shape - it previously failed with "list item is not a dict"
    # (issue #455).
    it "merges a single piped list-of-lists (the one-term form)" do
      value = j(%([[{"name": "a", "port": 1}], [{"name": "a", "host": "x"}, {"name": "b"}]]))
      result = engine.apply(value, %(lists_mergeby("name")))
      result.as_a.size.must_equal(2)
      result.as_a[0].as_h["name"].as_s.must_equal("a")
      result.as_a[0].as_h["port"].as_i.must_equal(1)
      result.as_a[0].as_h["host"].as_s.must_equal("x")
      result.as_a[1].as_h["name"].as_s.must_equal("b")
    end

    # The same flatten accepts bare dict elements mixed with list
    # elements (`for l in lists: extend(l) if list else append(l)`).
    it "flattens mixed list/dict elements in the one-term form" do
      value = j(%([[{"name": "a", "v": 1}], {"name": "b", "v": 2}]))
      result = engine.apply(value, %(lists_mergeby("name")))
      result.as_a.map { |i| i.as_h["name"].as_s }.must_equal(["a", "b"])
    end

    it "replaces nested dicts wholesale with recursive=False (default)" do
      value = j(%([{"name": "a", "opts": {"x": 1, "y": 2}}]))
      result = engine.apply(value, %(lists_mergeby([{"name": "a", "opts": {"z": 3}}], "name")))
      result.as_a[0].as_h["opts"].as_h.size.must_equal(1)
      result.as_a[0].as_h["opts"].as_h["z"]?.try(&.as_i).must_equal(3)
    end

    it "deep-merges nested dicts with recursive=True" do
      value = j(%([{"name": "a", "opts": {"x": 1, "y": 2}}]))
      result = engine.apply(value, %(lists_mergeby([{"name": "a", "opts": {"z": 3}}], "name", recursive=True)))
      result.as_a[0].as_h["opts"].as_h["x"].as_i.must_equal(1)
      result.as_a[0].as_h["opts"].as_h["y"].as_i.must_equal(2)
      result.as_a[0].as_h["opts"].as_h["z"].as_i.must_equal(3)
    end

    it "appends colliding list values with list_merge=append" do
      value = j(%([{"name": "a", "tags": ["x"]}]))
      result = engine.apply(value, %(lists_mergeby([{"name": "a", "tags": ["y"]}], "name", list_merge='append')))
      result.as_a[0].as_h["tags"].as_a.map(&.as_s).must_equal(["x", "y"])
    end

    it "sorts the merged list by the merge-key value, not first-seen order (strings)" do
      value = j(%([{"k": "b", "v": 2}, {"k": "c", "v": 3}, {"k": "a", "v": 1}]))
      result = engine.apply(value, %(lists_mergeby([], "k")))
      result.as_a.map(&.as_h["k"].as_s).must_equal(["a", "b", "c"])
    end

    it "sorts the merged list numerically when all merge-key values are numbers" do
      value = j(%([{"k": 10, "v": "x"}, {"k": 2, "v": "y"}, {"k": 1, "v": "z"}]))
      result = engine.apply(value, %(lists_mergeby([], "k")))
      result.as_a.map(&.as_h["v"].as_s).must_equal(["z", "y", "x"])
    end

    it "keeps first-seen order for merge-key values Python could not compare (mixed types)" do
      value = j(%([{"k": "b", "v": 1}, {"k": 5, "v": 2}]))
      result = engine.apply(value, %(lists_mergeby([], "k")))
      result.as_a.map(&.as_h["v"].as_i).must_equal([1, 2])
    end

    it "raises when a list item is not a dict" do
      value = j(%([{"name": "a"}, "nope"]))
      assert_raises_message(KrikriJinja::TemplateError,
        "The filter plugin 'community.general.lists_mergeby' failed: " \
        "Elements of list arguments for lists_mergeby must be dictionaries. nope is <class 'str'>") do
        engine.apply(value, %(lists_mergeby([], "name")))
      end
    end

    it "formats a non-dict element with Python str() and its type tag" do
      value = j(%([[1, 2], [3]]))
      assert_raises_message(KrikriJinja::TemplateError,
        "The filter plugin 'community.general.lists_mergeby' failed: " \
        "Elements of list arguments for lists_mergeby must be dictionaries. 1 is <class 'int'>") do
        engine.apply(value, %(lists_mergeby("x")))
      end
    end

    it "skips items that lack the merge key" do
      value = j(%([{"name": "a"}]))
      result = engine.apply(value, %(lists_mergeby([{"x": 1}], "name")))
      result.as_a.map(&.as_h["name"].as_s).must_equal(["a"])
    end

    it "rejects a non-list argument before the merge key" do
      value = j(%([{"k": 1}]))
      assert_raises_message(KrikriJinja::TemplateError,
        "The filter plugin 'community.general.lists_mergeby' failed: " \
        "All arguments before the argument index for community.general.lists_mergeby must be lists. 5 is <class 'int'>") do
        engine.apply(value, %(lists_mergeby(5, "k")))
      end
    end

    it "rejects a non-string merge key with community.general's type error" do
      value = j(%([{"k": 1}]))
      assert_raises_message(KrikriJinja::TemplateError,
        "The filter plugin 'community.general.lists_mergeby' failed: " \
        "First argument after the lists for community.general.lists_mergeby must be string. 5 is <class 'int'>") do
        engine.apply(value, %(lists_mergeby([{"k": 2}], 5)))
      end
    end

    it "rejects a marked bigint merge key as an int" do
      value = j(%([[{"k": 1}], [{"k": 2}]]))
      vars = Hash(String, JSON::Any).new
      vars["mkey"] = JSON::Any.new(Krikri.bigint_sentinel("100000000000000000000"))
      scoped = Krikri::VariableSubstitutor::FilterEngine.new(vars)
      assert_raises_message(KrikriJinja::TemplateError,
        "The filter plugin 'community.general.lists_mergeby' failed: " \
        "First argument after the lists for community.general.lists_mergeby must be string. " \
        "100000000000000000000 is <class 'int'>") do
        scoped.apply(value, %(lists_mergeby(mkey)))
      end
    end

    it "rejects an invalid list_merge value when merging multiple lists" do
      value = j(%([{"name": "a", "v": [1]}]))
      assert_raises_message(KrikriJinja::TemplateError,
        "The filter plugin 'community.general.lists_mergeby' failed: " \
        "merge_hash: 'list_merge' argument can only be equal to 'replace', 'keep', 'append', 'prepend', 'append_rp' or 'prepend_rp'") do
        engine.apply(value, %(lists_mergeby([{"name": "a", "v": [2]}], "name", list_merge='bogus')))
      end
    end

    it "resolves the merge key from a variable reference, not just a literal" do
      vars = Hash(String, JSON::Any).new
      vars["mkey"] = JSON::Any.new("name")
      scoped = Krikri::VariableSubstitutor::FilterEngine.new(vars)
      value = j(%([{"name": "a", "v": 1}]))
      result = scoped.apply(value, %(lists_mergeby([{"name": "a", "w": 2}], mkey)))
      result.as_a[0].as_h["w"].as_i.must_equal(2)
    end

    # Upstream raises AnsibleFilterError("At least one list and index
    # are needed.") when len(terms) < 2 (community.general
    # lists_mergeby.py): the piped list alone is one term with no
    # merge key (issue #3804).
    it "raises the upstream wording when no merge key argument is given" do
      value = j(%([{"name": "a"}]))
      assert_raises_message(Exception, "At least one list and index are needed.") do
        engine.apply(value, %(lists_mergeby))
      end
    end

    it "raises the same wording for the community.general FQCN spelling" do
      value = j(%([{"name": "a"}]))
      assert_raises_message(Exception, "At least one list and index are needed.") do
        engine.apply(value, %(community.general.lists_mergeby))
      end
    end
  end
end

describe "krikri-jinja native lists_mergeby registration (lists_mergeby_test.cr)" do
  # The same #3804 wording on the pure krikri-jinja engine path (a
  # `.j2` template or any render that bypasses the hand-rolled
  # evaluator's dispatch), which delegates to the ONE native
  # registration in krikri_jinja_filters.cr.
  it "raises the upstream wording when piped with no arguments" do
    assert_raises_message(KrikriJinja::TemplateError, "At least one list and index are needed.") do
      krikri_jinja_render(%({{ [{'name': 'a'}] | lists_mergeby }}))
    end
  end

  it "raises community.general's type error for a non-string merge key" do
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'community.general.lists_mergeby' failed: " \
      "First argument after the lists for community.general.lists_mergeby must be string. 5 is <class 'int'>") do
      krikri_jinja_render(%({{ [{'k': 1}] | lists_mergeby([{'k': 2}], 5) }}))
    end
  end

  it "raises community.general's type error for a bigint merge key" do
    assert_raises_message(KrikriJinja::TemplateError,
      "The filter plugin 'community.general.lists_mergeby' failed: " \
      "First argument after the lists for community.general.lists_mergeby must be string. " \
      "100000000000000000000 is <class 'int'>") do
      krikri_jinja_render(%({{ [[{'k': 1}], [{'k': 2}]] | community.general.lists_mergeby(100000000000000000000) }}))
    end
  end
end
