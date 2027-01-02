require "../minitest_helper"
require "file_utils"
require "../../src/krikri/variable_substitutor/expression_evaluator"
require "../../src/krikri/variable_substitutor/jinja_renderer"
# Pull in the Ansible-specific the Jinja engine filter registrations (to_datetime
# etc.), as template_action_plugin.cr does for every real template-rendering
# binary - without this the ExpressionEvaluator's Jinja engine env has none of them.
require "../../src/krikri/krikri_jinja_filters"

describe Krikri::VariableSubstitutor::ExpressionEvaluator do
  it "dispatches simple lookups" do
    v = Hash(String, JSON::Any).new
    v["name"] = JSON::Any.new("ada")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("name").must_equal("ada")
  end

  it "dispatches nested lookups" do
    v = Hash(String, JSON::Any).new
    v["user"] = JSON.parse(%({"name": "ada"}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("user.name").must_equal("ada")
  end

  it "dispatches indexed access" do
    v = Hash(String, JSON::Any).new
    v["items"] = JSON.parse(%(["a", "b"]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("items[0]").must_equal("a")
  end

  it "resolves integer character indexing on a STRING through the full evaluator, matching Jinja2/Python str[0]" do
    # Real bug (round 72000 triage, louim.bedrock-site-protect): the
    # ansible_python_version fact was already populated, but its consumer
    # idiom `passlib_package[ansible_python_version[0]]` (and the task
    # name `"...for python {{ ansible_python_version[0] }}"`) still
    # rendered "undefined" - the hand-rolled VariableLookup#index_into
    # handled String indexing fine, but the evaluate_bracket_expr
    # dispatch is engine-first, and the Jinja engine resolved a
    # String integer-subscript to Undefined (its indexable? check no
    # longer recognized String on modern Crystal) without ever falling
    # back. `passlib_package` then keyed on the literal "undefined".
    v = Hash(String, JSON::Any).new
    v["ansible_python_version"] = JSON::Any.new("3.10.12")
    v["passlib_package"] = JSON.parse(%({"3": "python3-passlib", "2": "python-passlib"}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("ansible_python_version[0]").must_equal("3")
    evaluator.evaluate("ansible_python_version[-1]").must_equal("2")
    evaluator.evaluate("'3.10.12'[0]").must_equal("3")
    evaluator.evaluate("passlib_package[ansible_python_version[0]]").must_equal("python3-passlib")
  end

  it "dispatches comparisons before filters" do
    # Real Python/Jinja2 stringifies a comparison result as "True"/
    # "False" (capitalized), not Crystal's lowercase - verified directly
    # against real Python's own jinja2.Environment.
    v = Hash(String, JSON::Any).new
    v["rc"] = JSON::Any.new(0_i64)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("rc == 0").must_equal("True")
  end

  it "applies a filter to a simple variable" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(missing | default('fallback'))).must_equal("fallback")
  end

  it "evaluates a filter combined with a comparison in the same expression" do
    # Real, previously-shipped bug: has_comparison? matched before the `|`
    # check, so `mylist | length > 0` routed entirely to
    # ComparisonEvaluator with the filter chain still attached to the
    # operand text, which it had no way to evaluate - this always
    # returned "false" regardless of the actual list, in *any* {{ }}
    # substitution context (debug: msg:, when:, etc.), not just when:'s
    # own bare-conditional path.
    v = Hash(String, JSON::Any).new
    v["mylist"] = JSON::Any.new([JSON::Any.new("a"), JSON::Any.new("b"), JSON::Any.new("c")])
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("mylist | length > 0").must_equal("True")

    v["mylist"] = JSON::Any.new([] of JSON::Any)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("mylist | length > 0").must_equal("False")
  end

  it "fails an ordering comparison on a missing attribute with ansible's read wording" do
    # A task registered while SKIPPED carries no stdout, and real ansible
    # (2.21.6, live-verified) fails `{{ results_cap.stdout.find('differs')
    # >= 1 }}` at the attribute READ, not at the comparison: "object of
    # type 'dict' has no attribute 'stdout'". The operand used to resolve
    # to JSON null, so the task died with Python's NoneType ordering
    # TypeError instead (issue #1732, pgkehle.nodejs).
    v = Hash(String, JSON::Any).new
    v["results_cap"] = JSON.parse(%({"skipped": true, "changed": false}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::UndefinedVariableError,
      "object of type 'dict' has no attribute 'stdout'") do
      evaluator.evaluate("results_cap.stdout.find('differs') >= 1")
    end
  end

  it "fails an ordering comparison on an undefined name with ansible's undefined wording" do
    # Same read-time failure for a name nothing defines: real reports
    # "'missing_var' is undefined", never the NoneType ordering TypeError
    # the null-resolved operand produced (live-verified vs 2.21.6).
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::UndefinedVariableError,
      "'missing_var' is undefined") do
      evaluator.evaluate("missing_var >= 1")
    end
  end

  it "keeps the ordering TypeError for two genuinely incomparable operands" do
    # The undefined-read probe declines here, so a real Python TypeError
    # still surfaces as one (live-verified vs 2.21.6: "'>=' not supported
    # between instances of 'str' and 'int'").
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::VariableSubstitutor::ComparisonTypeError,
      /'>=' not supported between instances of 'str' and 'int'/) do
      evaluator.evaluate("'x' >= 1")
    end
  end

  it "keeps an empty first/last failure out of the undefined-read wording" do
    # `first`/`last` on an empty sequence is Jinja's StopIteration, a FILTER
    # runtime failure real words bare ("No first item, sequence was empty."),
    # not the undefined READ the probe recovers. Escalating it as an undefined
    # variable turned a `when:`'s expected conditional-evaluation failure into
    # an uncaught error that killed the run (issue #548).
    v = Hash(String, JSON::Any).new
    v["empty"] = JSON::Any.new([] of JSON::Any)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "No first item, sequence was empty.") do
      evaluator.evaluate("empty | first == 'y'")
    end
  end

  it "fails a filter that iterates none with the filter plugin's own wording" do
    # Real 2.21.6 fails `{{ none | unique }}` / `{{ none | list }}` with
    # "The filter plugin 'ansible.builtin.<name>' failed: 'NoneType' object
    # is not iterable". The hand-rolled chain reduces a non-iterable operand
    # to an EMPTY sequence ([] / ""), so retrying the engine's failure there
    # made the task succeed where real fails it (issue #2892).
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.unique' failed: 'NoneType' object is not iterable") do
      evaluator.evaluate("none | unique")
    end
    assert_raises_message(Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.list' failed: 'NoneType' object is not iterable") do
      evaluator.evaluate("none | list")
    end
    # A TRUTHY non-iterable is Python's TypeError in every one of these
    # filters too, under the same wrapper (live-verified vs 2.21.6).
    assert_raises_message(Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.select' failed: 'int' object is not iterable") do
      evaluator.evaluate("5 | select('equalto', 1) | list")
    end
  end

  it "keeps a wide template integer literal an int instead of demoting it to Float64" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("9999999999999999999999").must_equal("9999999999999999999999")
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.reverse' failed: argument must be iterable: 'int' object is not iterable") do
      evaluator.evaluate("9999999999999999999999 | reverse")
    end
    assert_raises_message(Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.sort' failed: 'int' object is not iterable") do
      evaluator.evaluate("9999999999999999999999 | sort")
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.first' failed: 'int' object is not iterable") do
      evaluator.evaluate("9999999999999999999999 | first")
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError,
      "The filter plugin 'ansible.builtin.last' failed: 'int' object is not reversible") do
      evaluator.evaluate("9999999999999999999999 | last")
    end
  end

  it "answers an empty LIST for jinja's generator filters over none" do
    # do_select/do_map/do_selectattr/do_rejectattr/do_reject open with
    # `if value:`, so a falsy None yields nothing and real 2.21.6 answers
    # the list [] - not the string "[]" the engine's text fallback rendered
    # for every one of these chains (issue #2892).
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    ["none | select('equalto', 1) | list",
     "none | map(attribute='a') | list",
     "none | selectattr('a') | list",
     "none | rejectattr('a') | list",
     "none | reject('equalto', 1) | list"].each do |expr|
      value = evaluator.evaluate_structured(expr)
      if value.nil?
        flunk("#{expr} evaluated to nothing")
      else
        value.raw.must_equal([] of JSON::Any)
      end
    end
  end

  it "keeps none's native type when a variable's own value is one span" do
    # `v: "{{ none }}"` IS None in real ansible, so `v | join(',')` fails
    # "'NoneType' object is not iterable" there. Re-rendering the value as
    # TEXT printed None as "", which read as an empty sequence and let the
    # chain succeed (issue #2892).
    v = Hash(String, JSON::Any).new
    v["v"] = JSON::Any.new("{{ none }}")
    sub = Krikri::VarSubstitutor.new(vars: v)
    assert_raises_message(Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.join' failed: 'NoneType' object is not iterable") do
      sub.substitute("{{ v | join(',') }}", strict: true)
    end
  end

  it "evaluates range(stop) with the | list filter, matching Python's range()" do
    # Real bug found benchmarking a perf playbook: `loop: "{{ range(1, 11)
    # | list }}"` silently resolved to nil (fell through to plain variable
    # lookup on the literal text "range(1, 11)", always undefined),
    # running the loop body once with `item` undefined instead of 10
    # times.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("range(3) | list").must_equal(%([0,1,2]))
  end

  it "evaluates bare range(stop) with no filter at all" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("range(3)").must_equal(%([0,1,2]))
  end

  it "evaluates range(start, stop)" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("range(1, 11) | list").must_equal(%([1,2,3,4,5,6,7,8,9,10]))
  end

  it "evaluates range(start, stop, step) including a negative step" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("range(0, 10, 2) | list").must_equal(%([0,2,4,6,8]))
    evaluator.evaluate("range(5, 0, -1) | list").must_equal(%([5,4,3,2,1]))
  end

  it "evaluates range() arguments that are themselves variables" do
    v = Hash(String, JSON::Any).new
    v["n"] = JSON::Any.new(4_i64)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("range(1, n) | list").must_equal(%([1,2,3]))
  end

  it "defaults lookup('first_found', ...) with no paths: to the role's ROOT dir, not vars/" do
    # Probed live against ansible-core 2.19.4: the lookup form's no-paths:
    # search stack is the role's ROOT directory first, then role
    # root/tasks, then the play basedir -
    # vars/, files/, and templates/ are NOT searched at all (that
    # per-subdir behavior belongs to the with_first_found: KEYWORD form,
    # which picks its subdir from the task's action name). The role's
    # own vars/Debian.yml here must NOT be found - probed: Ansible
    # returns [] (skip: true) in exactly this fixture. Previously this
    # engine's default roots included "vars" and returned the vars file,
    # which Frzk.chrony's include_tasks then tried to run as a task list.
    role_dir = PluginSpecHelper.tmp_path("first_found_role_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "Debian.yml"), "greeting: hello\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["params"] = JSON.parse(%({"files": ["Debian.yml"], "skip": true}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('first_found', params)").wont_equal(File.join(role_dir, "vars", "Debian.yml"))
  end

  it "defaults lookup('first_found', ...) with no paths: to the role's tasks/ dir" do
    # Probed live against ansible-core 2.19.4: role root first, then the
    # role's own tasks/ dir; vars/ is never part of the no-paths: search.
    # ipr-cnrs.glpi_agent's own idiom (`include_tasks: "{{ lookup('
    # first_found', params) }}"` with `params: {files: ['{{
    # ansible_distribution }}.yml']}` and NO `paths:`, from the role's
    # own tasks/main.yml) relies on the tasks/ entry - Ansible
    # resolves its own tasks/Debian.yml there.
    role_dir = PluginSpecHelper.tmp_path("first_found_tasks_default_spec")
    Dir.mkdir_p(File.join(role_dir, "tasks"))
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "tasks", "Debian.yml"), "- debug: {msg: correct}\n")
    File.write(File.join(role_dir, "vars", "Debian.yml"), "wrong_marker: true\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["params"] = JSON.parse(%({"files": ["Debian.yml"]}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('first_found', params)").must_equal(File.join(role_dir, "tasks", "Debian.yml"))
  end

  it "role ROOT beats role tasks/ in the no-paths: default search" do
    # Probed live against ansible-core 2.19.4: with Debian.yml present at
    # BOTH the role root and role root/tasks, the lookup form returned
    # the ROLE ROOT copy.
    role_dir = PluginSpecHelper.tmp_path("first_found_root_priority_spec")
    Dir.mkdir_p(File.join(role_dir, "tasks"))
    File.write(File.join(role_dir, "Debian.yml"), "root copy\n")
    File.write(File.join(role_dir, "tasks", "Debian.yml"), "tasks copy\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["params"] = JSON.parse(%({"files": ["Debian.yml"]}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('first_found', params)").must_equal(File.join(role_dir, "Debian.yml"))
  end

  it "does NOT search files/ or templates/ in the no-paths: default (only the with_ keyword form does)" do
    # Probed live against ansible-core 2.19.4: a candidate existing ONLY
    # under role root/files/ (or templates/) is NOT found by the lookup
    # form with no paths: (Ansible returned [] with skip: true).
    # The old "files has priority" default root found it here -
    # contradicting Ansible.
    role_dir = PluginSpecHelper.tmp_path("first_found_files_priority_spec")
    Dir.mkdir_p(File.join(role_dir, "tasks"))
    Dir.mkdir_p(File.join(role_dir, "files"))
    Dir.mkdir_p(File.join(role_dir, "templates"))
    File.write(File.join(role_dir, "files", "Debian.yml"), "wrong\n")
    File.write(File.join(role_dir, "templates", "Debian.yml"), "wrong\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["params"] = JSON.parse(%({"files": ["Debian.yml"], "skip": true}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('first_found', params)").wont_equal(File.join(role_dir, "files", "Debian.yml"))
    evaluator.evaluate("lookup('first_found', params)").wont_equal(File.join(role_dir, "templates", "Debian.yml"))
  end

  it "no-paths: default falls back to the play basedir (playbook_dir) after the role roots" do
    # Probed live against ansible-core 2.19.4: a role task whose candidate
    # exists ONLY in the play basedir (the playbook's own directory) IS
    # found - real path_dwim_relative_stack appends basedir as its last
    # resort. Previously the role roots were the whole search and the
    # play-dir file was missed.
    role_dir = PluginSpecHelper.tmp_path("first_found_playdir_spec", "roles", "fallback_role")
    play_dir = PluginSpecHelper.tmp_path("first_found_playdir_spec")
    Dir.mkdir_p(File.join(role_dir, "tasks"))
    File.write(File.join(play_dir, "Debian.yml"), "play dir copy\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["playbook_dir"] = JSON::Any.new(play_dir)
    v["params"] = JSON.parse(%({"files": ["Debian.yml"]}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('first_found', params)").must_equal(File.join(play_dir, "Debian.yml"))
  end

  it "accepts a fully-qualified lookup plugin name, not just the bare one" do
    # Real bug found benchmarking several juju4.* roles (bind, cribl,
    # ollama, opkssh, openwebui, ...), which all share this exact idiom:
    # `include_vars: "{{ lookup('ansible.builtin.first_found', params)
    # }}"` - the FQCN spelling, not the bare "first_found" every other
    # first_found spec above uses. evaluate_lookup's `case lookup_type`
    # only ever matched the bare form, so this fell through every branch
    # to the final "undefined" fallback regardless of whether any
    # candidate file actually existed - failing "file not found:
    # undefined" for every one of these roles.
    role_dir = PluginSpecHelper.tmp_path("first_found_fqcn_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "Debian.yml"), "greeting: hello\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["params"] = JSON.parse(%({"files": ["Debian.yml"]}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('ansible.builtin.first_found', params)").must_equal(File.join(role_dir, "Debian.yml"))
  end

  it "accepts a TEMPLATED SCALAR files: value (renders it, does not drop it as an empty list)" do
    # Real bug found benchmarking idiv_biodiversity.systemd_timesyncd
    # (round 74011): the role's own vars/main.yml builds the candidates
    # through a templated scalar - `__vars_files: { files: "{{ candidates
    # | map('regex_replace', '$', '.yml') | list }}", paths: [vars] }` -
    # and the task is `include_vars: "{{ lookup('first_found',
    # __vars_files) }}"`. The params dict deliberately reaches
    # #evaluate_first_found RAW (nested {{ }} intact, first_found_params's
    # own doing), so `files` arrived as the unrendered STRING and the old
    # bare `as_a?` in #lookup_array silently dropped it as an EMPTY
    # candidate list - first_found "found nothing" no matter what files
    # existed, and include_vars: failed "file not found: undefined" where
    # Ansible (verified live against 2.19.4) templates the whole term
    # and finds vars/ubuntu_22.yml.
    role_dir = PluginSpecHelper.tmp_path("first_found_templated_scalar_files_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "ubuntu_22.yml"), "greeting: hello\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["ansible_distribution"] = JSON::Any.new("Ubuntu")
    v["ansible_distribution_major_version"] = JSON::Any.new("22")
    v["candidates"] = JSON.parse(%(["{{ ansible_distribution | lower }}_{{ ansible_distribution_major_version }}", "default"]))
    v["params"] = JSON.parse(%({"files": "{{ candidates | map('regex_replace', '$', '.yml') | list }}", "paths": ["vars"]}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('first_found', params)").must_equal(File.join(role_dir, "vars", "ubuntu_22.yml"))
  end

  it "raises the Ansible error when first_found finds nothing and skip is not set" do
    # Verified live against ansible-core 2.19.4: a no-match first_found
    # lookup FAILS the task ("The lookup plugin 'first_found' failed: No
    # file was found when using first_found."); the old "undefined"
    # sentinel return leaked that string into the consumer instead
    # (include_vars:'s "file not found: undefined").
    role_dir = PluginSpecHelper.tmp_path("first_found_no_match_spec")
    Dir.mkdir_p(role_dir)

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["params"] = JSON.parse(%({"files": ["Missing.yml"], "paths": ["vars"]}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::FirstFoundLookupError, "No file was found when using first_found") do
      evaluator.evaluate("lookup('first_found', params)")
    end
  end

  it "returns [] when first_found finds nothing with skip: true" do
    # Verified live against ansible-core 2.19.4: `X{{ lookup('first_
    # found', {'files': ['nope.yml'], 'paths': ['vars'], 'skip': true})
    # }}Y` renders "X[]Y" - the old code returned the "undefined" sentinel
    # for the skip case too, so a chained default(...) never fired.
    role_dir = PluginSpecHelper.tmp_path("first_found_skip_spec")
    Dir.mkdir_p(role_dir)

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["params"] = JSON.parse(%({"files": ["Missing.yml"], "paths": ["vars"], "skip": true}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('first_found', params)").must_equal("[]")
  end

  it "strictly fails a templated scalar files: whose own expression references an undefined variable" do
    # Ansible templates the lookup's term before the plugin sees it,
    # so an undefined variable inside a templated `files:` scalar fails
    # the calling task - the strict per-entry rendering the literal-list
    # form already had must apply to the scalar form too.
    role_dir = PluginSpecHelper.tmp_path("first_found_scalar_undefined_spec")
    Dir.mkdir_p(role_dir)

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["params"] = JSON.parse(%({"files": "{{ nope_var }}.yml", "paths": ["vars"]}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises(Krikri::UndefinedVariableError) do
      evaluator.evaluate("lookup('first_found', params)")
    end
  end

  it "resolves lookup('fileglob', ...) to a real (possibly empty) list of matching files" do
    # Real bug found via PowerDNS.pdns's own per-loop-item `when: lookup(
    # 'ansible.builtin.fileglob', role_path ~ '/vars/' ~ item, wantlist=
    # True) | length > 0` guard on an `include_vars:` loop (the standard
    # "generic to specific OS vars file, skip whichever don't exist"
    # idiom) - the FUNCTION-call form of fileglob (distinct from the
    # `map('fileglob')` FILTER form FilterEngine already handled) was
    # entirely unimplemented, falling to the "undefined" string fallback
    # - `"undefined" | length > 0` is true (9 chars), so the guard always
    # ran `include_vars:` even for files that don't exist, failing with
    # "file not found" where Ansible just skips the loop iteration.
    role_dir = PluginSpecHelper.tmp_path("fileglob_lookup_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "Debian.yml"), "greeting: hello\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    # wantlist=True is the shape the role uses: a plain lookup() comma-joins
    # the matching paths into one string (live-verified vs 2.21.6), so only
    # the list form has the match COUNT as its length.
    evaluator.evaluate("lookup('ansible.builtin.fileglob', role_path ~ '/vars/Debian.yml', wantlist=True) | length")
      .must_equal("1")
    evaluator.evaluate("lookup('ansible.builtin.fileglob', role_path ~ '/vars/Debian-13.yml', wantlist=True) | length")
      .must_equal("0")
  end

  it "resolves a RELATIVE fileglob pattern against the role search path, not the process CWD" do
    # Real bug found benchmarking pluggero.common_pkgs and pluggero.
    # user_setup (round 400041/400044, same author): both drive a
    # looped include_tasks through
    # `lookup('ansible.builtin.fileglob', 'tasks/*.yml').split(',')
    # | reject('search', 'main.yml') | reject('search', 'noauto_*')
    # | sort` - a RELATIVE glob pattern. Ansible's fileglob lookup
    # dwims relative patterns against the role search stack (probed
    # live against 2.19.4: 'tasks/*.yml' from a role task finds
    # <role>/tasks/*.yml), but krikri globbed against the process CWD
    # (the playbook's directory), found nothing, and the whole loop
    # collapsed to a single skipped task where Ansible expanded
    # it into the role's per-play task files. Also probed live: an
    # unmatched relative name falls through to the play dir (here:
    # role first, then the playbook's own directory).
    role_dir = PluginSpecHelper.tmp_path("fileglob_relative_spec")
    Dir.mkdir_p(File.join(role_dir, "tasks"))
    File.write(File.join(role_dir, "tasks", "01_install.yml"), "- debug: msg=hi\n")
    File.write(File.join(role_dir, "tasks", "02_remove.yml"), "- debug: msg=hi\n")
    File.write(File.join(role_dir, "tasks", "main.yml"), "- debug: msg=hi\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('ansible.builtin.fileglob', 'tasks/*.yml', wantlist=True) | length")
      .must_equal("3")
  end

  it "still honors an explicit absolute paths: entry, unaffected by role-relative resolution" do
    role_dir = PluginSpecHelper.tmp_path("first_found_explicit_paths_spec")
    Dir.mkdir_p(File.join(role_dir, "otherdir"))
    File.write(File.join(role_dir, "otherdir", "x.yml"), "greeting: hello\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["params"] = JSON.parse(%({"files": ["x.yml"], "paths": [#{File.join(role_dir, "otherdir").to_json}]}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('first_found', params)").must_equal(File.join(role_dir, "otherdir", "x.yml"))
  end

  it "normalises .. in an explicit absolute paths: entry, like ansible's normpath/unfrackpath" do
    # Real ansible-core 2.19 runs the found path through
    # normpath/unfrackpath, so the lookup result is the collapsed path -
    # `paths: ["<role>/otherdir/../vars"]` resolves to
    # `<role>/vars/x.yml`, not the un-normalised join. The lookup form
    # must match (the with_first_found: keyword form is covered by an
    # integration test over the same rule).
    role_dir = PluginSpecHelper.tmp_path("first_found_normalized_paths_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    Dir.mkdir_p(File.join(role_dir, "otherdir"))
    File.write(File.join(role_dir, "vars", "x.yml"), "greeting: hello\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["params"] = JSON.parse(%({"files": ["x.yml"], "paths": ["#{role_dir}/otherdir/../vars"]}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('first_found', params)").must_equal(File.join(role_dir, "vars", "x.yml"))
  end

  it "finds an ABSOLUTE first_found candidate directly, whatever the search roots are" do
    # perdu.nagios's own `include_vars: "{{ lookup('first_found',
    # platform_vars_files, errors='ignore') }}"` with `{{ role_path }}/vars/...`
    # candidates (issue #1847): every entry renders ABSOLUTE. Real ansible's
    # path_dwim_relative_stack checks an absolute source against the
    # filesystem directly and returns it, so the last candidate
    # (vars/main.yml) is found and the task is ok. Joining it under each
    # search root matched nothing, errors='ignore' yielded "", and
    # include_vars then resolved that empty path to the role's vars/
    # DIRECTORY and failed with "YAML parsing failed: read <role>/vars: Is a
    # directory".
    role_dir = PluginSpecHelper.tmp_path("first_found_absolute_candidate_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "main.yml"), "_nagios_packages: {}\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["platform_vars_files"] = JSON.parse(
      %({"files": ["#{role_dir}/vars/missing.yml", "#{role_dir}/vars/main.yml"]}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('first_found', platform_vars_files, errors='ignore')")
      .must_equal(File.join(role_dir, "vars", "main.yml"))
  end

  it "finds an ABSOLUTE candidate in a bare LIST first_found term with no paths:" do
    # The LIST/STRING term shape - `lookup('first_found', include_files,
    # errors='ignore')` with the candidate list itself as the term, no
    # files:/paths: dict - takes the same candidate resolution as the dict
    # form (issue #1852's check-mode replay of perdu.nagios: the role's
    # first_found runs identically under --check, where ansible still finds
    # the absolute vars/main.yml entry). The files: dict synthesized from the
    # list had each absolute entry joined under the default search roots, so
    # nothing matched and errors='ignore' handed back an empty result. An
    # absolute candidate is its own path, exactly as ansible's
    # path_dwim_relative_stack treats it.
    role_dir = PluginSpecHelper.tmp_path("first_found_absolute_list_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "main.yml"), "_nagios_packages: {}\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["platform_vars_files"] = JSON.parse(
      %(["#{role_dir}/vars/missing.yml", "#{role_dir}/vars/main.yml"]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('first_found', platform_vars_files, errors='ignore')")
      .must_equal(File.join(role_dir, "vars", "main.yml"))
  end

  it "parses an inline first_found DICT literal whose files: value is a variable holding the candidate list" do
    # Real bug found benchmarking AerisCloud.vault (round 83346): the
    # DICT form passed INLINE (not through a params variable) with a
    # task-local vars: candidate list -
    #
    #   include_vars: "{{ lookup('first_found', {'files': var_files,
    #     'paths': [ 'vars' ]}) }}"
    #   vars:
    #     var_files:
    #       - "{{ ansible_distribution }}.yml"
    #       - "{{ ansible_os_family }}.yml"
    #
    # first_found_params resolved the dict literal through the plain
    # variable-reference resolver (nil) and then the +/-operand fallback
    # (also nil, its literal branch only knows `[...]` arrays), so the
    # whole lookup collapsed to the literal text "undefined" and
    # include_vars failed "file not found: undefined" - without even
    # trying the individual candidates, where vars/Debian.yml exists
    # (Ansible: Ubuntu.yml misses, Debian.yml is found).
    role_dir = PluginSpecHelper.tmp_path("first_found_inline_dict_var_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "Debian.yml"), "greeting: hello\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["ansible_distribution"] = JSON::Any.new("Ubuntu")
    v["ansible_os_family"] = JSON::Any.new("Debian")
    v["var_files"] = JSON.parse(%(["{{ ansible_distribution }}.yml", "{{ ansible_os_family }}.yml"]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('first_found', {'files': var_files, 'paths': [ 'vars' ]})))
      .must_equal(File.join(role_dir, "vars", "Debian.yml"))
  end

  it "parses an inline first_found DICT literal with a fully inline files: list, nested templates included" do
    role_dir = PluginSpecHelper.tmp_path("first_found_inline_dict_literal_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "Debian.yml"), "greeting: hello\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["ansible_distribution"] = JSON::Any.new("Ubuntu")
    v["ansible_os_family"] = JSON::Any.new("Debian")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('first_found', {'files': ['{{ ansible_distribution }}.yml', 'Debian.yml'], 'paths': ['vars']})))
      .must_equal(File.join(role_dir, "vars", "Debian.yml"))
  end

  it "keeps nested candidate templates RAW inside an inline dict literal so an undefined one still fails strictly" do
    # The inline-dict parsing must not pre-render the files: entries
    # leniently (which would turn '{{ ansible_facts.os_family }}.yml'
    # into "undefined.yml" and silently lose to a later default.yml) -
    # strict per-entry rendering in evaluate_first_found must still see
    # them, same as the params-variable dict form.
    role_dir = PluginSpecHelper.tmp_path("first_found_inline_dict_strict_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "default.yml"), "greeting: hello\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises(Krikri::UndefinedVariableError) do
      evaluator.evaluate(%(lookup('first_found', {'files': ['{{ ansible_facts.os_family }}.yml', 'default.yml'], 'paths': ['vars']})))
    end
  end

  it "evaluates a quoted string literal piped into a filter chain" do
    # `{{ 'foo' | upper }}` - a literal, not a variable, as the chain's
    # head. Previously the base-value resolution in evaluate_with_filter
    # only understood a bare variable name, `(...)`, `range(...)`, or
    # `[...]` indexing as the chain's head - a quoted literal fell to the
    # plain-lookup fallback, treating the literal text (quotes included)
    # as a variable NAME to resolve, always undefined.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("'hello' | upper").must_equal("HELLO")
    evaluator.evaluate("'/var/log/mysql/mysql.err' | dirname").must_equal("/var/log/mysql")
  end

  it "resolves an explicit relative paths: entry against the role dir, not cwd" do
    # The actual real-world spelling that broke geerlingguy.docker/mysql/
    # postgresql: `paths: ['vars']`, an explicit but RELATIVE entry -
    # previously joined straight against the process's cwd
    # ("vars/Debian.yml"), essentially never the role's own vars/ dir a
    # ansible-playbook run resolves it against.
    role_dir = PluginSpecHelper.tmp_path("first_found_relative_paths_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "Debian.yml"), "greeting: hello\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["params"] = JSON.parse(%({"files": ["Debian.yml"], "paths": ["vars"]}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('first_found', params)").must_equal(File.join(role_dir, "vars", "Debian.yml"))
  end

  it "supports query('first_found', ...) as a real list, not just lookup()" do
    # Real bug found benchmarking buluma.confluence (round 165):
    # `query(...)` (Ansible's lookup(..., wantlist=True) shorthand,
    # the standard idiom for `loop: "{{ query('first_found', params)
    # }}"`) was entirely unrecognized - only `lookup(` was matched,
    # so `query(...)` fell through to a plain variable-name lookup on
    # the literal call text, always "undefined".
    role_dir = PluginSpecHelper.tmp_path("query_first_found_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "Debian.yml"), "greeting: hello\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["params"] = JSON.parse(%({"files": ["Debian.yml"], "paths": ["vars"]}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("query('first_found', params)").must_equal(%([#{File.join(role_dir, "vars", "Debian.yml").to_json}]))
  end

  it "query('first_found', ...) with no match returns an empty list, not a single undefined item" do
    # skip: true is what makes a no-match first_found tolerate the miss
    # (Ansible FAILS the task without it - see the no-match spec
    # above); without that flag this used to return the "undefined"
    # sentinel string here instead.
    v = Hash(String, JSON::Any).new
    v["params"] = JSON.parse(%({"files": ["NoSuchFile.yml"], "paths": ["/nonexistent"], "skip": true}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("query('first_found', params)").must_equal("[]")
  end

  it "query('<lookup type that exists nowhere>', ...) fails the task like ansible (issue #751)" do
    # Originally pinned the opposite behavior (found in a 150-role
    # overnight round, manala.cron): an unimplemented lookup type fell
    # back to the literal "undefined" sentinel, which #evaluate_query
    # wrapped AS DATA into a one-element ["undefined"] array, so the
    # loop ran once with a bogus item. Two things changed since: the
    # manala.cron scenario itself now RUNS the role's real custom
    # lookup plugin through the custom-python dispatch, and - issue
    # #751, live-verified vs ansible-core 2.19 - a name that exists
    # NOWHERE (no native handler, no custom lookup_plugins/<name>.py,
    # no installed collection's plugins/lookup) is task-fatal in real,
    # not an empty list.
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    ex = assert_raises(Krikri::PythonLookupRunner::LookupError) do
      evaluator.evaluate("query('totally_custom_unimplemented_lookup', [])")
    end
    ex.message.must_equal("The lookup plugin 'totally_custom_unimplemented_lookup' was not found.")
  end

  it "resolves a first_found paths: entry relative to the role's tasks/ dir, not just role_path itself" do
    # buluma.confluence's own idiom: `paths: ['../vars']`, meant to be
    # interpreted relative to the INCLUDING TASK FILE's own directory
    # (tasks/main.yml -> tasks/../vars == role_dir/vars) -
    # ansible-playbook resolves it this way; this engine previously only
    # ever tried role_path itself as the base (role_dir/../vars, one
    # level too far up), never finding the real file.
    role_dir = PluginSpecHelper.tmp_path("first_found_tasks_relative_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    Dir.mkdir_p(File.join(role_dir, "tasks"))
    File.write(File.join(role_dir, "vars", "Debian.yml"), "greeting: hello\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["params"] = JSON.parse(%({"files": ["Debian.yml"], "paths": ["../vars"]}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('first_found', params)").must_equal(File.join(role_dir, "vars", "Debian.yml"))
  end

  it "evaluates lookup('env', 'VAR') for both a set and an unset environment variable" do
    # Real bug found benchmarking ansible-community.ansible-vault's own
    # `vault_version: "{{ lookup('env', 'VAULT_VERSION') | default(
    # '2.0.3', true) }}"` - lookup('env', ...) was entirely unimplemented
    # (only 'first_found' was), always "undefined" regardless of the
    # real env var.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    begin
      ENV["CRYSTAL_ANSIBLE_SPEC_ENV_LOOKUP_TEST"] = "hello"
      evaluator.evaluate("lookup('env', 'CRYSTAL_ANSIBLE_SPEC_ENV_LOOKUP_TEST')").must_equal("hello")
    ensure
      ENV.delete("CRYSTAL_ANSIBLE_SPEC_ENV_LOOKUP_TEST")
    end

    evaluator.evaluate("lookup('env', 'CRYSTAL_ANSIBLE_SPEC_ENV_LOOKUP_TEST')").must_equal("")
  end

  it "honors lookup('env', 'VAR', default=...) for a missing environment variable" do
    # Ansible's env lookup templates its `default=` option and uses it for
    # a missing variable (live-verified vs 2.19.11:
    # `lookup('env', 'X', default='fallback')` renders "fallback"); the
    # `default=undef()` shape makes the lookup's value genuinely
    # undefined, which is what philnewm.houdini's credentials probe
    # (`lookup('env', 'SIDEFX_CLIENT_ID', default=undef()) is defined`)
    # relies on to fail the play when the env vars are absent. The
    # lenient evaluator carries the undefined shape as its "undefined"
    # sentinel; the strict raise is covered by the substitutor-level
    # test below.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate("lookup('env', 'CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT', default='fallback')").must_equal("fallback")
    evaluator.evaluate("lookup('env', 'CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT', default=undef())").must_equal("undefined")
  end

  it "fails a strict consumer of lookup('env', 'VAR', default=undef()) with the plugin's own hint" do
    # ansible-core 2.19.11 (live-verified): rendering
    # `{{ lookup('env', 'X', default=undef()) }}` in a module arg fails
    # with "The environment variable 'X' is not set." - the undefined
    # marker is consumed strictly, exactly like a missing variable would
    # be - while `| default('fb')` still catches it ("fb") and an
    # `is defined` guard answers False.
    v = Hash(String, JSON::Any).new
    sub = Krikri::VarSubstitutor.new(vars: v)

    e = assert_raises(Krikri::UndefinedVariableError) do
      sub.substitute("value={{ lookup('env', 'CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT', default=undef()) }}", strict: true)
    end
    e.message.must_equal("The environment variable 'CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT' is not set.")

    sub.substitute("value={{ lookup('env', 'CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT', default=undef()) | default('fb') }}", strict: true)
      .must_equal("value=fb")
  end

  it "consumes query()/q() env default=undef() provenance like the bare lookup() sites (issue #3463)" do
    # ansible-core 2.21.6 (live-verified): `query('env', 'X', default=undef())`
    # returns a LIST holding the undefined element; a bare strict consumer
    # fails with the env plugin's own hint, exactly like lookup() - while
    # `is defined` answers True (the list is defined) and `| default(...)`
    # still fails (default only catches an undefined HEAD, not an element).
    # The lenient evaluator carries the collapsed "undefined"/"[]" shape.
    v = Hash(String, JSON::Any).new
    sub = Krikri::VarSubstitutor.new(vars: v)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate("query('env', 'CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT', default=undef())").must_equal("[]")

    e = assert_raises(Krikri::UndefinedVariableError) do
      sub.substitute("value={{ query('env', 'CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT', default=undef()) }}", strict: true)
    end
    e.message.must_equal("The environment variable 'CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT' is not set.")

    e = assert_raises(Krikri::UndefinedVariableError) do
      sub.substitute("value={{ q('env', 'CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT', default=undef()) }}", strict: true)
    end
    e.message.must_equal("The environment variable 'CRYSTAL_ANSIBLE_SPEC_ENV_UNDEF_DEFAULT' is not set.")
  end

  it "renders a nested {{ }} span inside a lookup() string argument before using it" do
    # Ansible supports (with a deprecation warning) a lookup plugin
    # argument that is itself a quoted string CONTAINING a `{{ }}` span,
    # e.g. `lookup('file', "{{ dir }}/{{ name }}.txt")` - the inner span
    # gets rendered first, then the lookup runs against the real path.
    # Found via bodsch.tomcat's own checksum-file parsing: `lookup(
    # "file", "{{ tomcat_local_tmp_directory }}/apache-tomcat-{{
    # tomcat_version }}.tar.gz.sha512")`. Previously the literal path
    # text (quotes stripped, `{{ }}` markers untouched) was handed
    # straight to File.read, which never found the file - the lookup's
    # own "undefined" fallback then flowed into a real get_url: checksum
    # comparison ("checksum mismatch: expected undefined, got <real
    # sha512>") instead of the actual downloaded file's checksum.
    dir = File.tempname("expr_eval_lookup_spec")
    Dir.mkdir(dir)
    File.write(File.join(dir, "greeting.txt"), "hello there")

    v = Hash(String, JSON::Any).new
    v["mydir"] = JSON::Any.new(dir)
    v["myname"] = JSON::Any.new("greeting")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate(%(lookup("file", "{{ mydir }}/{{ myname }}.txt"))).must_equal("hello there")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "evaluates lookup('vars', name) as an indirect variable lookup" do
    v = Hash(String, JSON::Any).new
    v["env_prod_port"] = JSON::Any.new(8080_i64)
    v["target_env"] = JSON::Any.new("prod")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate(%(lookup('vars', 'env_' + target_env + '_port'))).must_equal("8080")
  end

  # Ansible's own vars lookup plugin RAISES (AnsibleUndefinedVariable,
  # "No variable named 'X' was found.") for a missing key with no
  # `default=` kwarg - it does not silently yield a placeholder. Found via
  # galaxyproject.galaxy's `set_fact: "{{ item }}": "{{ lookup('vars',
  # '__' ~ item) }}"`: krikri previously returned the literal string
  # "undefined", the set_fact "succeeded", and the play diverged 20+ tasks
  # later instead of failing right at the lookup like Ansible does.
  it "raises (does not silently return 'undefined') for lookup('vars', ...) on a missing key with no default" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    assert_raises_message(Krikri::UndefinedVariableError, /No variable named 'no_such_variable' was found\./) do
      evaluator.evaluate(%(lookup('vars', 'no_such_variable')))
    end
  end

  it "returns the evaluated default for lookup('vars', ...) on a missing key with an explicit default" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate(%(lookup('vars', 'no_such_variable', default='fallback_value'))).must_equal("fallback_value")
  end

  it "evaluates lookup('file', path) reading a controller-side file, trailing newline stripped" do
    path = PluginSpecHelper.tmp_path("lookup_file_test.txt")
    Dir.mkdir_p(File.dirname(path))
    File.write(path, "secret-content\n")

    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('file', '#{path}'))).must_equal("secret-content")
  end

  # Real bug found benchmarking ansible-lockdown.windows_11_cis (round
  # 900733): its vars/main.yml does `lookup('file', './templates/
  # banner.txt')` against a file living at the role root's templates/,
  # NOT under files/. Ansible's `file` lookup resolves terms through
  # find_file_in_search_path's two-probe search order - `<dir>/files/<term>`
  # first, then `<dir>/<term>` directly - so the caller's own subdirectory
  # components reach the role root (live-verified against
  # ansible-playbook: the lookup succeeds; `files/` is a search HINT, not a
  # forced prefix). This engine used to unconditionally prepend files/,
  # failing with "File not found" on a path Ansible resolves.
  it "resolves a relative path with its own subdirectory component directly under the role root when no files/-prefixed match exists" do
    role_dir = PluginSpecHelper.tmp_path("lookup_relpath_role")
    Dir.mkdir_p(File.join(role_dir, "templates"))
    File.write(File.join(role_dir, "templates", "banner.txt"), "lockdown-banner\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('file', './templates/banner.txt'))).must_equal("lockdown-banner")
  end

  it "still resolves a bare filename under <role>/files/ when that is where the file is (files/ hint wins)" do
    role_dir = PluginSpecHelper.tmp_path("lookup_relpath_role")
    Dir.mkdir_p(File.join(role_dir, "files"))
    File.write(File.join(role_dir, "files", "plain.txt"), "from-files-dir\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('file', 'plain.txt'))).must_equal("from-files-dir")
  end

  # Real bug found benchmarking andrewrothstein.ssh-user-keygen (0.9.616):
  # Ansible's `file` lookup RAISES for a missing file ("Unable to
  # access the file '<path>': File not found"), failing the task's arg
  # finalization - it does NOT fall back to a placeholder the way a
  # genuinely-undefined VARIABLE reference does elsewhere in this
  # evaluator. The previous "undefined" fallback let the literal text
  # "undefined" get written straight into a real target file
  # (`~/.ssh/authorized_keys`, via `lookup('file', ssh_user_pubkey)` on
  # a host with no `~/.ssh/id_rsa.pub`) instead of failing like
  # Ansible does.
  it "raises (does not silently return 'undefined') for lookup('file', ...) on a missing file" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::LookupPluginError, /lookup plugin 'file' failed.*File not found/) do
      evaluator.evaluate(%(lookup('file', '/no/such/file/at/all')))
    end
  end

  it "evaluates lookup('pipe', command) running a local shell command" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('pipe', 'echo hello-from-pipe'))).must_equal("hello-from-pipe")
  end

  it "strips ALL trailing whitespace from lookup('pipe', ...) output, not just one newline" do
    # ansible's pipe.py returns `to_text(stdout).rstrip()`: a command
    # printing a blank line (`printf "x\n\n"`) or trailing spaces
    # (`printf "x  \t\n"`) yields "x" there. `chomp` left "x\n" and
    # "x  \t\n" behind (issue #1488).
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('pipe', 'printf "x\\n\\n"'))).must_equal("x")
    evaluator.evaluate(%(lookup('pipe', 'printf "x  \\t\\n"'))).must_equal("x")
  end

  it "renders a nested {{ }} span inside a lookup('pipe', ...) string argument (round 90013, ajeleznov.manage-known-hosts)" do
    # The role's own shape: `lookup('pipe', 'ssh-keyscan -t {{ ssh_key_type
    # }} {{ item }}{{ net_domain }}')` - ansible-core 2.19.4 renders
    # the inner spans before running the command (live-verified: the
    # lookup's failure message shows the fully-rendered command text) and
    # only WARNS about the embedded templates; this evaluator's
    # rerender_double_templated_literal handles the same rendering.
    v = Hash(String, JSON::Any).new
    v["ssh_key_type"] = JSON::Any.new("rsa")
    v["item"] = JSON::Any.new("denotsl959")
    v["net_domain"] = JSON::Any.new(".int.kn")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(
      %(lookup('pipe', 'echo -t {{ ssh_key_type }} {{ item }}{{ net_domain }}')),
    ).must_equal("-t rsa denotsl959.int.kn")
  end

  it "raises (does not silently return 'undefined') for lookup('pipe', ...) on a non-zero exit" do
    # Ansible's pipe lookup raises on ANY non-zero exit code
    # ("The lookup plugin 'pipe' failed: lookup_plugin.pipe(<cmd>)
    # returned <rc>", live-verified against 2.19.4, stdout discarded),
    # failing the task's arg finalization. The old lenient "undefined"
    # sentinel here let ajeleznov.manage-known-hosts's failing
    # ssh-keyscan flow a literal "undefined" key into known_hosts and
    # the play run seven tasks past Ansible's hard stop.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::PipeLookupError, /lookup plugin 'pipe' failed: lookup_plugin\.pipe\(echo out; exit 3\) returned 3/) do
      evaluator.evaluate(%(lookup('pipe', 'echo out; exit 3')))
    end
  end

  it "returns an empty result instead of raising for lookup('pipe', ...) with errors='ignore'" do
    # Ansible's generic lookup errors='ignore' option swallows the
    # failure (live-verified against 2.19.4: `lookup('pipe', 'exit 7',
    # errors='ignore')` renders empty rather than failing).
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('pipe', 'exit 7', errors='ignore'))).must_equal("")
  end

  it "raises (does not silently return 'undefined') for lookup('lines', ...) on a non-zero exit" do
    # Ansible's lines lookup raises on ANY non-zero exit code
    # ("The lookup plugin 'lines' failed: lookup_plugin.lines(<cmd>)
    # returned <rc>"), failing the task's arg finalization - the same
    # hard stop pipe above makes. The old lenient "undefined" sentinel
    # here let a failing with_lines command (tksarah.fetch-files's cat
    # of a missing filelist, issue #866) degrade instead of failing.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::PythonLookupRunner::LookupError, /lookup plugin 'lines' failed: lookup_plugin\.lines\(echo out; exit 3\) returned 3/) do
      evaluator.evaluate(%(lookup('lines', 'echo out; exit 3')))
    end
    evaluator.evaluate(%(lookup('lines', 'exit 3', errors='ignore'))).must_equal("")
  end

  it "evaluates lookup('template', path) rendering a local .j2 file against expression vars" do
    path = PluginSpecHelper.tmp_path("lookup_template_test.j2")
    Dir.mkdir_p(File.dirname(path))
    File.write(path, "value is {{ my_var }}\n")

    v = Hash(String, JSON::Any).new
    v["my_var"] = JSON::Any.new("computed")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('template', '#{path}'))).must_equal("value is computed\n")
  end

  # Issue #3742: the hand-rolled template lookup keeps sentinel-shaped bytes
  # in both the looked-up file's literal text and variable values for the
  # caller's one display/wire unescape.
  it "keeps sentinel-shaped literal and variable bytes in hand-rolled lookup('template') output" do
    path = PluginSpecHelper.tmp_path("lookup_template_marker_test.j2")
    Dir.mkdir_p(File.dirname(path))
    raw = "\u{E000}\u{E000}N"
    File.write(path, "lit:#{raw}\nvar:{{ x }}\n")

    v = Hash(String, JSON::Any).new
    v["x"] = JSON::Any.new(Krikri.escape_user_markers(raw))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    rendered = evaluator.evaluate(%(lookup('template', '#{path}')))
    Krikri.unescape_user_markers(rendered).must_equal("lit:#{raw}\nvar:#{raw}\n")
  end

  # ansible-core's template lookup renders through its strict-undefined
  # engine, so a file reading a variable nothing defines fails the task
  # ('<var>' is undefined, issue #1512) instead of rendering an empty
  # value that a later module consumes as if it were real.
  it "fails lookup('template', path) when the file reads an undefined variable" do
    path = PluginSpecHelper.tmp_path("lookup_template_undefined_test.j2")
    Dir.mkdir_p(File.dirname(path))
    File.write(path, %(value: "{{ no_such_var }}"\n))

    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    error = assert_raises(Krikri::TemplateRenderUndefinedError) do
      evaluator.evaluate(%(lookup('template', '#{path}')))
    end
    error.message.must_equal("'no_such_var' is undefined")
    error.template_path.must_equal(path)

    guarded = PluginSpecHelper.tmp_path("lookup_template_default_test.j2")
    File.write(guarded, %(value: "{{ no_such_var | default('') }}"\n))
    evaluator.evaluate(%(lookup('template', '#{guarded}'))).must_equal(%(value: ""\n))
  end

  # Real find_file_in_search_path(variables, 'templates', term): a
  # RELATIVE lookup term resolves against the role's templates/ dir
  # first - the previous files/-only resolution rescued the failed
  # File.read into the literal "undefined" that blockinfile then wrote
  # into /etc/redis/redis.conf (hifis.redis, round 1300014).
  it "resolves a relative lookup('template', ...) term against the role's templates/ dir first" do
    role_dir = PluginSpecHelper.tmp_path("lookup_template_role_spec")
    Dir.mkdir_p(File.join(role_dir, "templates"))
    File.write(File.join(role_dir, "templates", "redis.conf.j2"), "from templates dir\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('template', 'redis.conf.j2'))).must_equal("from templates dir\n")
  end

  it "strips a leading #jinja2: directive line from lookup('template', path)'s rendered output" do
    # Real bug found benchmarking bimdata.ferm: its own get_vars.j2
    # opens with `#jinja2: lstrip_blocks: True` (a per-template Jinja2
    # config override, metadata for the renderer - Ansible strips
    # it before rendering, same as TemplateActionPlugin already does
    # for the `template:` module). This lookup plugin never did,
    # leaking the literal "#jinja2: ..." line into the returned text -
    # fatal for the role's own `| from_json` pipeline right after this
    # lookup, which saw that line prepended to the real JSON and raised
    # "invalid JSON input".
    path = PluginSpecHelper.tmp_path("lookup_template_jinja2_directive_test.j2")
    Dir.mkdir_p(File.dirname(path))
    File.write(path, "#jinja2: lstrip_blocks: True\nvalue is {{ my_var }}\n")

    v = Hash(String, JSON::Any).new
    v["my_var"] = JSON::Any.new("computed")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('template', '#{path}'))).must_equal("value is computed\n")
  end

  # Issue #3610: the literal-concatenated hand-rolled template lookup path
  # must honor the same lookup kwargs, #jinja2: header overrides and template
  # metadata vars as the krikri-jinja engine path.
  it "honors template lookup delimiter and trim options on the hand-rolled path" do
    brackets = PluginSpecHelper.tmp_path("handrolled_template_brackets_test.j2")
    Dir.mkdir_p(File.dirname(brackets))
    File.write(brackets, "[% x %]\n")
    comments = PluginSpecHelper.tmp_path("handrolled_template_comments_test.j2")
    File.write(comments, "[# hidden #]value={{ x }}\n")
    trim = PluginSpecHelper.tmp_path("handrolled_template_trim_test.j2")
    File.write(trim, "A\n{% if true %}\nB\n{% endif %}\n")

    v = {"x" => JSON::Any.new("XVAL")}
    sub = Krikri::VarSubstitutor.new(vars: v, host_name: "localhost")
    sub.substitute("X{{ lookup('template', '#{brackets}', variable_start_string='[%', variable_end_string='%]') }}", output: true)
      .must_equal("XXVAL\n")
    sub.substitute("X{{ lookup('template', '#{comments}', comment_start_string='[#', comment_end_string='#]') }}", output: true)
      .must_equal("Xvalue=XVAL\n")
    sub.substitute("X{{ lookup('template', '#{trim}', trim_blocks=false) }}", output: true)
      .must_equal("XA\n\nB\n")
  end

  it "honors #jinja2 header options and injects metadata vars on the hand-rolled template path" do
    header = PluginSpecHelper.tmp_path("handrolled_template_header_test.j2")
    Dir.mkdir_p(File.dirname(header))
    File.write(header, "#jinja2:variable_start_string:\"[%\",variable_end_string:\"%]\"\n[% x %]\n")
    header_trim = PluginSpecHelper.tmp_path("handrolled_template_header_trim_test.j2")
    File.write(header_trim, "#jinja2: trim_blocks: False\nA\n{% if true %}\nB\n{% endif %}\n")
    meta = PluginSpecHelper.tmp_path("handrolled_template_meta_test.j2")
    File.write(meta, "PATH={{ template_path }}\nFULL={{ template_fullpath }}\nDEST={{ template_destpath }}\n" \
                     "MANAGED={{ ansible_managed }}\nDEFINED={{ [template_host is defined, template_uid is defined, template_mtime is defined, template_run_date is defined] | join(',') }}\n")
    override = PluginSpecHelper.tmp_path("handrolled_template_override_test.j2")
    File.write(override, "OVERRIDE={{ template_path }}\n")

    v = {"x" => JSON::Any.new("XVAL")}
    sub = Krikri::VarSubstitutor.new(vars: v, host_name: "localhost")
    sub.substitute("X{{ lookup('template', '#{header}') }}", output: true).must_equal("XXVAL\n")
    sub.substitute("X{{ lookup('template', '#{header_trim}', trim_blocks=true) }}", output: true).must_equal("XA\n\nB\n")
    rendered = sub.substitute("X{{ lookup('template', '#{meta}') }}", output: true)
    rendered.must_include("PATH=#{meta}\nFULL=#{File.expand_path(meta)}\nDEST=\nMANAGED=Ansible managed\nDEFINED=True,True,True,True")
    sub.substitute("X{{ lookup('template', '#{override}', template_vars=dict(template_path='override-path')) }}", output: true)
      .must_equal("XOVERRIDE=override-path\n")
  end

  it "evaluates lookup('template', path, template_vars=dict(...)) merging the kwarg's dict into the rendered template's own vars" do
    # Real bug found benchmarking bimdata.ferm's own defaults/main.yml:
    # `_ferm_rules: "{{ lookup('template', 'get_vars.j2', template_vars=
    # dict(app_name='ferm', var_type='rule')) | from_json }}"` -
    # Ansible's own template lookup plugin merges template_vars='s dict
    # into the vars available to the rendered template, on top of (never
    # replacing) the calling context's own vars. Entirely ignored
    # before - the template rendered with app_name/var_type undefined
    # regardless of what template_vars= actually passed.
    path = PluginSpecHelper.tmp_path("lookup_template_vars_kwarg_test.j2")
    Dir.mkdir_p(File.dirname(path))
    File.write(path, "{{ app_name }}-{{ my_var }}\n")

    v = Hash(String, JSON::Any).new
    v["my_var"] = JSON::Any.new("computed")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('template', '#{path}', template_vars=dict(app_name='ferm')))).must_equal("ferm-computed\n")
  end

  it "evaluates lookup('password', path) generating and persisting a password across calls" do
    path = PluginSpecHelper.tmp_path("lookup_password_test.txt")
    File.delete(path) if File.exists?(path)

    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    first = evaluator.evaluate(%(lookup('password', '#{path}')))
    first.wont_be_empty
    File.exists?(path).must_equal(true)

    second = evaluator.evaluate(%(lookup('password', '#{path}')))
    second.must_equal(first)
    File.delete(path)
  end

  # `/dev/null` is Ansible's own "generate one, don't save it"
  # idiom. The generic "file exists -> read it back" branch used to win
  # (that path does exist and reads empty), so every such lookup
  # returned "" - imntreal.smallstep_ca then wrote empty password files
  # and `step ca init --password-file=<empty>` prompted interactively.
  it "evaluates lookup('password', '/dev/null') as a fresh unsaved password" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    first = evaluator.evaluate(%(lookup('password', '/dev/null')))
    first.wont_be_empty
    first.size.must_equal(20)

    second = evaluator.evaluate(%(lookup('password', '/dev/null')))
    second.wont_equal(first)

    evaluator.evaluate(%(lookup('password', '/dev/null length=12'))).size.must_equal(12)
    File.size("/dev/null").must_equal(0)
  end

  it "evaluates lookup('password', ...) honoring length=" do
    path = PluginSpecHelper.tmp_path("lookup_password_length_test.txt")
    File.delete(path) if File.exists?(path)

    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    result = evaluator.evaluate(%(lookup('password', '#{path} length=8')))
    result.size.must_equal(8)
    File.delete(path)
  end

  it "evaluates lookup('dict', ...) as a list of {key, value} dicts" do
    v = Hash(String, JSON::Any).new
    v["mydict"] = JSON.parse(%({"a": 1, "b": 2}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    result = JSON.parse(evaluator.evaluate("lookup('dict', mydict)"))
    result.as_a.map { |item| {item["key"].as_s, item["value"].as_i} }.must_equal([{"a", 1}, {"b", 2}])
  end

  # ansible-core's _invoke_lookup does ",".join(result) and, on the
  # TypeError that raises, unwraps a length-1 result - a plain lookup()
  # (no wantlist=True) whose list result carries exactly ONE non-string
  # element yields the element itself, not a one-element list (issue
  # #698, verified live vs ansible 2.19.11).
  it "unwraps a one-element non-string lookup() result like ansible (issue #698)" do
    v = Hash(String, JSON::Any).new
    v["one"] = JSON.parse(%({"a": 1}))
    v["two"] = JSON.parse(%({"a": 1, "b": 2}))
    v["five"] = JSON.parse(%([5]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    substitute = Krikri::VarSubstitutor.new(vars: v, host_name: "localhost")

    evaluator.evaluate("lookup('dict', one)").must_equal("{'key': 'a', 'value': 1}")
    substitute.substitute(%({{ lookup('items', five) + 1 }}), output: true).must_equal("6")
    JSON.parse(evaluator.evaluate("lookup('dict', two)")).as_a.size.must_equal(2)
    JSON.parse(evaluator.evaluate("query('dict', one)")).as_a.size.must_equal(1)
  end

  it "evaluates lookup('list', ...) returning every term as a list" do
    v = Hash(String, JSON::Any).new
    v["a"] = JSON::Any.new(1_i64)
    v["b"] = JSON::Any.new(2_i64)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    JSON.parse(evaluator.evaluate("lookup('list', a, b)")).as_a.map(&.as_i).must_equal([1, 2])
  end

  it "evaluates lookup('items', ...) flattening list terms one level" do
    v = Hash(String, JSON::Any).new
    v["l1"] = JSON.parse(%([1, 2]))
    v["l2"] = JSON.parse(%([3, 4]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    JSON.parse(evaluator.evaluate("lookup('items', l1, l2)")).as_a.map(&.as_i).must_equal([1, 2, 3, 4])
  end

  # Issue #842: a trailing `*sequence` call argument is Jinja2 argument
  # unpacking, not multiplication - live-verified against ansible-core
  # 2.19.11, where `lookup('items', *t)` with t=['a', 'b'] is exactly
  # `lookup('items', 'a', 'b')` (one term each, so the all-string result
  # comma-joins), `*[]` contributes no term and the empty result stays
  # "[]", and `range(*[1, 4])` is range(1, 4).
  it "unpacks a trailing *sequence argument into lookup terms (issue #842)" do
    v = Hash(String, JSON::Any).new
    v["t"] = JSON.parse(%(["a", "b"]))
    v["n"] = JSON.parse(%([1, 4]))
    v["empty"] = JSON.parse(%([]))
    substitute = Krikri::VarSubstitutor.new(vars: v, host_name: "localhost")

    substitute.substitute(%({{ lookup('items', *t) }}), output: true).must_equal("a,b")
    substitute.substitute(%({{ lookup('items', 'x', *t) }}), output: true).must_equal("x,a,b")
    substitute.substitute(%({{ lookup('items', *empty) }}), output: true).must_equal("[]")
    substitute.substitute(%({{ query('items', *t) }}), output: true).must_equal("['a', 'b']")
    substitute.substitute(%({{ range(*n) | list }}), output: true).must_equal("[1, 2, 3]")
  end

  it "evaluates lookup('flattened', ...) deep-flattening nested list terms" do
    v = Hash(String, JSON::Any).new
    v["l1"] = JSON.parse(%([1, [2, 3]]))
    v["l2"] = JSON.parse(%(4))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    # Live-verified vs ansible-playbook 2.19: a lookup() result holding
    # non-string elements keeps the real list (",".join raises TypeError
    # there and the sequence is returned as-is); only all-string results
    # comma-join. The rendered form is the list's Python repr, the way a
    # list renders inside template text there.
    evaluator.evaluate("lookup('flattened', l1, l2)").must_equal("[1, 2, 3, 4]")
    JSON.parse(evaluator.evaluate("lookup('flattened', l1, l2, wantlist=True)")).as_a.map(&.as_i).must_equal([1, 2, 3, 4])
  end

  it "evaluates lookup('together', ...) zipping lists, padding shorter ones with null" do
    v = Hash(String, JSON::Any).new
    v["l1"] = JSON.parse(%([1, 2, 3]))
    v["l2"] = JSON.parse(%(["x", "y"]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    result = JSON.parse(evaluator.evaluate("lookup('together', l1, l2)")).as_a
    result[0].as_a.must_equal([JSON::Any.new(1_i64), JSON::Any.new("x")])
    result[2].as_a[1].raw.must_be_nil
  end

  it "evaluates lookup('nested', ...) as a Cartesian product" do
    v = Hash(String, JSON::Any).new
    v["l1"] = JSON.parse(%(["a", "b"]))
    v["l2"] = JSON.parse(%([1, 2]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    result = JSON.parse(evaluator.evaluate("lookup('nested', l1, l2)")).as_a
    result.map { |row| row.as_a.map(&.to_s) }.must_equal([["a", "1"], ["a", "2"], ["b", "1"], ["b", "2"]])
  end

  it "supports q(...) as a full alias for query(...)" do
    # Real bug found benchmarking nephelaiio.devtools: `q(...)` is
    # Ansible's documented short alias for `query(...)` (same lookup
    # dispatch, always the list form) - only `query(` was matched, so
    # `q('first_found', include_files, errors='ignore')` fell through to
    # a plain variable-name lookup on the literal call text, "undefined".
    role_dir = PluginSpecHelper.tmp_path("q_first_found_alias_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "Debian.yml"), "greeting: hello\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["params"] = JSON.parse(%({"files": ["Debian.yml"], "paths": ["vars"]}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("q('first_found', params)").must_equal(%([#{File.join(role_dir, "vars", "Debian.yml").to_json}]))
    evaluator.evaluate("query('first_found', params)").must_equal(%([#{File.join(role_dir, "vars", "Debian.yml").to_json}]))
  end

  it "resolves a first_found search-list argument that is itself a variable holding a LIST" do
    # Real bug found benchmarking nephelaiio.devtools: its own idiom is
    #   include_vars: "{{ item }}"
    #   vars:
    #     include_files:
    #       - "vars/{{ ansible_distribution }}-{{ ... }}.yml"
    #       - "vars/{{ ansible_os_family }}.yml"
    #   loop: "{{ q('first_found', include_files, errors='ignore') }}"
    # Real first_found accepts, besides the {files:, paths:, skip:} DICT
    # form, a plain LIST term (flattened recursively into file candidates)
    # and a single STRING filename. This engine's evaluate_first_found
    # only handled the dict form - a list-valued variable name resolved
    # fine, then hit `params.as_h? || return "undefined"` and first_found
    # "found nothing" no matter what actually existed, so the loop was
    # empty and include_vars loaded nothing.
    role_dir = PluginSpecHelper.tmp_path("q_first_found_list_term_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "Debian.yml"), "greeting: hello\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["ansible_distribution"] = JSON::Any.new("Debian")
    v["include_files"] = JSON.parse(%(["vars/{{ ansible_distribution }}.yml", "vars/default.yml"]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("q('first_found', include_files, errors='ignore')").must_equal(%([#{File.join(role_dir, "vars", "Debian.yml").to_json}]))
    evaluator.evaluate("query('first_found', include_files)").must_equal(%([#{File.join(role_dir, "vars", "Debian.yml").to_json}]))
    evaluator.evaluate("lookup('first_found', include_files)").must_equal(File.join(role_dir, "vars", "Debian.yml"))
  end

  it "first_found with a list term and errors='ignore' returns [] on no match instead of failing" do
    # Ansible's generic lookup `errors='ignore'` option swallows the
    # no-match failure and returns an empty result - with the list term
    # form there is no `skip:` sub-key to set, so `errors='ignore'` is
    # the ONLY way the calling role (nephelaiio.devtools again) can
    # tolerate a host where no candidate exists.
    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new("/nonexistent-role")
    v["include_files"] = JSON.parse(%(["NoSuchFile.yml"]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("q('first_found', include_files, errors='ignore')").must_equal("[]")
    assert_raises_message(Krikri::FirstFoundLookupError, "No file was found when using first_found") do
      evaluator.evaluate("q('first_found', include_files)")
    end
  end

  it "strips trailing keyword arguments from lookup(...) positional terms" do
    # Real bug found benchmarking weakcamel.loki:
    # `lookup('nested', __loki_checksums, loki_bins, wantlist=True)` fed
    # the `wantlist=True` kwarg into the Cartesian product as a third
    # "list" term - it resolved to nothing, and any list x empty = empty,
    # collapsing the whole loop to zero iterations (Ansible iterates
    # the real product of the two lists).
    v = Hash(String, JSON::Any).new
    v["l1"] = JSON.parse(%(["a", "b"]))
    v["l2"] = JSON.parse(%([1, 2]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    result = JSON.parse(evaluator.evaluate("lookup('nested', l1, l2, wantlist=True)")).as_a
    result.map { |row| row.as_a.map(&.to_s) }.must_equal([["a", "1"], ["a", "2"], ["b", "1"], ["b", "2"]])

    # The common no-kwarg form must behave exactly as before.
    no_kwarg = JSON.parse(evaluator.evaluate("lookup('nested', l1, l2)")).as_a
    no_kwarg.map { |row| row.as_a.map(&.to_s) }.must_equal([["a", "1"], ["a", "2"], ["b", "1"], ["b", "2"]])

    # query()/q() take the same kwarg-stripping path (via evaluate_lookup's
    # generic delegation).
    result = JSON.parse(evaluator.evaluate("q('nested', l1, l2, wantlist=True)")).as_a
    result.map { |row| row.as_a.map(&.to_s) }.must_equal([["a", "1"], ["a", "2"], ["b", "1"], ["b", "2"]])
  end

  it "evaluates query('lines', ...) splitting command output into a list of lines" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    JSON.parse(evaluator.evaluate(%(query('lines', 'printf "a\\nb\\nc\\n"')))).as_a.map(&.as_s).must_equal(["a", "b", "c"])
  end

  it "evaluates query('varnames', ...) returning matching variable NAMES, not values" do
    v = Hash(String, JSON::Any).new
    v["nginx_port"] = JSON::Any.new(80_i64)
    v["nginx_host"] = JSON::Any.new("example.com")
    v["apache_port"] = JSON::Any.new(8080_i64)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    result = JSON.parse(evaluator.evaluate(%(query('varnames', '^nginx_')))).as_a.map(&.as_s).sort!
    result.must_equal(["nginx_host", "nginx_port"])
  end

  it "evaluates query('sequence', ...) generating a numeric range" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    JSON.parse(evaluator.evaluate(%(query('sequence', 'start=1 end=3')))).as_a.map(&.as_s).must_equal(["1", "2", "3"])
  end

  it "evaluates query('sequence', ...) honoring the shorthand :format slot and rejecting space-separated format=" do
    # A space-separated `format=` after the shortcut is NOT the plugin's
    # shortcut form: real's SHORTCUT regex needs the whole term, so the mix
    # reaches parse_kv as a free-form argument and is refused (live-verified
    # vs 2.21.6). The format belongs in the shortcut's own `:format` slot.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    JSON.parse(evaluator.evaluate(%(query('sequence', '1-3:web%02d')))).as_a.map(&.as_s).must_equal(["web01", "web02", "web03"])
    assert_raises_message(Krikri::LookupPluginError,
      "The lookup plugin 'sequence' failed: unrecognized arguments to with_sequence: ['_raw_params']") do
      evaluator.evaluate(%(query('sequence', '1-3 format=web%02d')))
    end
  end

  it "evaluates query('sequence', ...) honoring the bare-count and /stride/:format shortcuts" do
    # The plugin's own shortcut grammar: [start-]end[/stride][:format]
    # (live-verified vs ansible-core 2.21.6).
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    JSON.parse(evaluator.evaluate(%(query('sequence', '5')))).as_a.map(&.as_s).must_equal(["1", "2", "3", "4", "5"])
    JSON.parse(evaluator.evaluate(%(query('sequence', '2-10/2')))).as_a.map(&.as_s).must_equal(["2", "4", "6", "8", "10"])
    JSON.parse(evaluator.evaluate(%(query('sequence', '4:host%02d')))).as_a.map(&.as_s).must_equal(["host01", "host02", "host03", "host04"])
  end

  it "fails query('sequence', ...) on a backwards range without a negative stride" do
    # ansible-core's sequence plugin sanity_check passes neither range: a
    # positive stride with end < start (issue #2756) and a negative stride
    # with end > start are both task-fatal, where krikri used to return [].
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    assert_raises_message(Krikri::LookupPluginError,
      "The lookup plugin 'sequence' failed: to count backwards make stride negative") do
      evaluator.evaluate(%(query('sequence', 'start=1 end=0')))
    end
    assert_raises_message(Krikri::LookupPluginError,
      "The lookup plugin 'sequence' failed: to count forward don't make stride negative") do
      evaluator.evaluate(%(query('sequence', 'start=1 end=3 stride=-1')))
    end
  end

  it "evaluates lookup('indexed_items', ...) as [index, item] pairs" do
    v = Hash(String, JSON::Any).new
    v["l"] = JSON.parse(%(["a", "b"]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    result = Krikri.parse_json_or_python_literal(evaluator.evaluate("lookup('indexed_items', l)")).as_a
    result.map { |pair| {pair[0].as_i, pair[1].as_s} }.must_equal([{0, "a"}, {1, "b"}])
  end

  it "evaluates lookup('random_choice', ...) returning one whole term as the choice" do
    v = Hash(String, JSON::Any).new
    v["l"] = JSON.parse(%(["only"]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    # random_choice picks one TERM out of the term list, never one of its
    # elements: a single list term is itself the choice (live-verified
    # against ansible-core 2.21.6, issue #2754).
    evaluator.evaluate("lookup('random_choice', l)").must_equal("['only']")
  end

  it "evaluates lookup('community.general.random_string', ...) generating a base64 secret" do
    # juju4.pocketid's own idiom: length=secretlength, base64=secretbase64,
    # both variables - the FQ collection name must reach the bare-name
    # dispatch, and the kwargs' VALUES may be variable references.
    v = Hash(String, JSON::Any).new
    v["secretlength"] = JSON::Any.new(64_i64)
    v["secretbase64"] = JSON.parse("true")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    result = evaluator.evaluate("lookup('community.general.random_string', length=secretlength, base64=secretbase64)")
    decoded = Base64.decode_string(result)
    decoded.size.must_equal(64)
    decoded.each_char.all? { |chr| chr.ascii_alphanumeric? || ('!'..'~').covers?(chr) }.must_equal(true)
  end

  it "evaluates lookup('community.general.random_string', ...) with default length 8" do
    # The bare spelling is NOT resolvable in real (issue #2762): ansible's
    # lookup loader only searches ansible.builtin plus the builtin runtime's
    # redirect table, which has no entry for random_string.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("lookup('community.general.random_string')").size.must_equal(8)
    assert_raises_message(Krikri::PythonLookupRunner::LookupError,
      "The lookup plugin 'random_string' was not found.") do
      evaluator.evaluate("lookup('random_string')")
    end
  end

  it "evaluates lookup('community.general.random_string', seed=...) reproducibly" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    first = evaluator.evaluate(%(lookup('community.general.random_string', length=16, seed='abc')))
    second = evaluator.evaluate(%(lookup('community.general.random_string', length=16, seed='abc')))
    first.size.must_equal(16)
    first.must_equal(second)
  end

  it "evaluates lookup('community.general.random_string', ...) honoring min_* guarantees against a restricted pool" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    result = evaluator.evaluate(%(lookup('community.general.random_string', length=5, min_upper=2, min_numeric=1, lower=false, numbers=false, special=false)))
    result.size.must_equal(5)
    result.count(&.ascii_uppercase?).must_equal(4)
    result.count(&.ascii_number?).must_equal(1)
  end

  it "raises lookup('community.general.random_string', ...) on an empty character pool like Ansible" do
    # The real plugin's get_random() is called unconditionally with the
    # built pool and raises even when the remaining count is zero, so
    # disabling every class flag fails the task there too - this mirrors
    # that rather than papering over it.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::LookupPluginError, "Available characters cannot be None, please change constraints") do
      evaluator.evaluate(%(lookup('community.general.random_string', length=3, upper=false, lower=false, numbers=false, special=false)))
    end
  end

  it "evaluates lookup('community.general.merge_variables', ...) returning initial_value when no variable matches" do
    # thulium_drake.sshd (round 813042): the role defines
    # sshd_configs: "{{ lookup('community.general.merge_variables',
    # '_sshd_configs__to_merge', pattern_type='suffix',
    # initial_value=[]) }}" with NO variable ending in the suffix -
    # Ansible returns the initial_value untouched (so
    # `when: sshd_configs | length > 0` skips cleanly), while the
    # missing lookup used to fall through to the "undefined" fallback
    # and hard-fail the loop as an UndefinedVariableError.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate("lookup('community.general.merge_variables', 'somesuffix', pattern_type='suffix', initial_value=[])").must_equal("[]")
    evaluator.evaluate("lookup('community.general.merge_variables', 'somesuffix', pattern_type='suffix', initial_value=[]) | length").must_equal("0")
    # The bare spelling is not resolvable in real (issue #2763).
    assert_raises_message(Krikri::PythonLookupRunner::LookupError,
      "The lookup plugin 'merge_variables' was not found.") do
      evaluator.evaluate("lookup('merge_variables', 'somesuffix', pattern_type='suffix', initial_value=[])")
    end
  end

  it "evaluates lookup('community.general.merge_variables', ...) concatenating matching list-valued variables in name order" do
    v = Hash(String, JSON::Any).new
    v["role_b__configs"] = JSON.parse(%(["b"]))
    v["role_a__configs"] = JSON.parse(%(["a"]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    # The plugin returns ONE element (the merged list), so query() keeps
    # [merged] and a plain lookup() unwraps it to the list itself.
    result = JSON.parse(evaluator.evaluate("query('community.general.merge_variables', '__configs', pattern_type='suffix')")).as_a[0].as_a
    result.map(&.as_s).must_equal(["a", "b"])
  end

  it "evaluates lookup('community.general.merge_variables', ...) deep-merging matching dicts with pattern_type='prefix'" do
    v = Hash(String, JSON::Any).new
    v["sshd__config_a"] = JSON.parse(%({"Port": 22, "PermitRootLogin": "yes"}))
    v["sshd__config_b"] = JSON.parse(%({"PasswordAuthentication": "no"}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    result = JSON.parse(evaluator.evaluate("query('community.general.merge_variables', 'sshd__config', pattern_type='prefix')")).as_a[0].as_h
    result["Port"].as_i.must_equal(22)
    result["PermitRootLogin"].as_s.must_equal("yes")
    result["PasswordAuthentication"].as_s.must_equal("no")
  end

  it "fails lookup('community.general.merge_variables', ...) when a key would be overwritten" do
    # 12.5.0's override option defaults to error, so a key defined by two
    # values fails the merge with the plugin's own conflict message, key path
    # included (issue #2799); krikri kept the later value silently. The
    # option only accepts error/warn/ignore.
    v = Hash(String, JSON::Any).new
    v["x_a"] = JSON.parse(%({"k": 1, "only_a": 1}))
    v["x_b"] = JSON.parse(%({"k": 2, "only_b": 2}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    assert_raises_message(Krikri::LookupPluginError,
      "The lookup plugin 'community.general.merge_variables' failed: The key 'k' with value '1' will be overwritten with value '2' from 'x_b.k'") do
      evaluator.evaluate("query('community.general.merge_variables', '^x_', initial_value={})")
    end
    ignored = JSON.parse(evaluator.evaluate("query('community.general.merge_variables', '^x_', initial_value={}, override='ignore')")).as_a[0].as_h
    ignored["k"].as_i.must_equal(2)
    assert_raises_message(Krikri::LookupPluginError,
      "The lookup plugin 'community.general.merge_variables' failed: Invalid value 'keep' for config 'override' for 'ansible_collections.community.general.plugins.lookup.merge_variables' lookup plugin.") do
      evaluator.evaluate("query('community.general.merge_variables', '^x_', override='keep')")
    end
  end

  it "fails lookup('community.general.merge_variables', ...) on mixed or unsupported value types" do
    # community.general 12.5.0 refuses to merge a list with a dict and any
    # value that is neither, including a non-list/dict initial_value (issue
    # #2763); krikri merged whatever it found.
    v = Hash(String, JSON::Any).new
    v["x_a"] = JSON.parse(%({"a": 1}))
    v["x_b"] = JSON.parse(%({"b": 2}))
    v["x_l"] = JSON.parse(%([1]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    assert_raises_message(Krikri::LookupPluginError,
      "The lookup plugin 'community.general.merge_variables' failed: Unable to merge, not all variables are of the same type") do
      evaluator.evaluate("query('community.general.merge_variables', '^x_', initial_value=[])")
    end
    assert_raises_message(Krikri::LookupPluginError,
      "The lookup plugin 'community.general.merge_variables' failed: Not supported type detected, variable must be a list or a dict: '0'") do
      evaluator.evaluate("query('community.general.merge_variables', '^zz_', initial_value=0)")
    end
  end

  it "evaluates lookup('subelements', ...) yielding [parent, child] pairs" do
    v = Hash(String, JSON::Any).new
    v["users"] = JSON.parse(%([{"name": "alice", "groups": ["a", "b"]}, {"name": "bob", "groups": ["c"]}]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    result = JSON.parse(evaluator.evaluate("lookup('subelements', users, 'groups')")).as_a
    result.size.must_equal(3)
    result[0].as_a[0].as_h["name"].as_s.must_equal("alice")
    result[0].as_a[1].as_s.must_equal("a")
  end

  # ansible's subelements lookup POPS the subkey out of each parent it walks,
  # so every yielded row's parent arrives without it (issue #2280).
  it "pops the subelements subkey out of each row's parent" do
    v = Hash(String, JSON::Any).new
    v["users"] = JSON.parse(%([{"name": "alice", "groups": ["a", "b"]}]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    result = JSON.parse(evaluator.evaluate("lookup('subelements', users, 'groups')")).as_a
    result.size.must_equal(2)
    result.each { |row| row.as_a[0].as_h.has_key?("groups").must_equal(false) }
    v["users"].as_a[0].as_h.has_key?("groups").must_equal(true)
  end

  it "evaluates lookup('csvfile', ...) finding a row by key and returning a column" do
    path = PluginSpecHelper.tmp_path("lookup_csvfile_test.csv")
    File.write(path, "alice,30,engineer\nbob,25,designer\n")

    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('csvfile', 'bob file=#{path} delimiter=, col=2'))).must_equal("designer")
    # TAB is the plugin's default delimiter (issue #2747), keycol/default
    # are honoured, and every term contributes a value.
    evaluator.evaluate(%(lookup('csvfile', 'bob file=#{path} col=0'))).must_equal("[]")
    evaluator.evaluate(%(lookup('csvfile', 'zz file=#{path} delimiter=, default=none'))).must_equal("none")
    # keycol names the column COMPARED against the key (0-based); it does
    # not search every column, so "designer" is never compared to column 1
    # while the numeric key that column holds does match (live-verified vs
    # ansible-core 2.21.6).
    evaluator.evaluate(%(lookup('csvfile', 'designer file=#{path} delimiter=, keycol=1 col=0'))).must_equal("[]")
    evaluator.evaluate(%(lookup('csvfile', '25 file=#{path} delimiter=, keycol=1 col=0'))).must_equal("bob")
    evaluator.evaluate(%(query('csvfile', 'bob file=#{path} delimiter=, col=2', 'alice file=#{path} delimiter=, col=2'))).must_equal(%(["designer","engineer"]))
    File.delete(path)
  end

  it "evaluates lookup('ini', ...) reading a value from a section" do
    path = PluginSpecHelper.tmp_path("lookup_ini_test.ini")
    File.write(path, "[web]\nport = 8080\n\n[db]\nport = 5432\n")

    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('ini', 'port section=db file=#{path}'))).must_equal("5432")
    # configparser lowercases option names unless case_sensitive is a
    # KWARG, every term contributes, and a vanished section fails
    # (issue #2748).
    evaluator.evaluate(%(lookup('ini', 'PORT section=db file=#{path}'))).must_equal("5432")
    evaluator.evaluate(%(lookup('ini', 'port section=db file=#{path}', 'port section=web file=#{path}'))).must_equal("5432,8080")
    assert_raises_message(Krikri::PythonLookupRunner::LookupError, "No section 'nope'") do
      evaluator.evaluate(%(lookup('ini', 'port section=nope file=#{path}')))
    end
    File.delete(path)
  end

  # Ansible's ini lookup hard-fails a file it cannot find in any search
  # path ("Invalid filename None." - the None filename find_file_in_
  # search_path answered), never degrading to a default/empty result
  # (live-verified vs 2.19.11, issue #774); krikri used to answer the
  # "undefined" sentinel here.
  it "fails lookup('ini', ...) on a missing file instead of answering undefined" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::PythonLookupRunner::LookupError, "Invalid filename None.") do
      evaluator.evaluate("lookup('ini', 'k type=properties file=#{PluginSpecHelper.tmp_path("no_such_ini_774.conf")}')")
    end
  end

  it "evaluates lookup('unvault', ...) decrypting a file with the session's vault password" do
    with_vault do
      path = PluginSpecHelper.tmp_path("lookup_unvault_test.txt")
      File.write(path, Krikri::Vault.encrypt("top secret", "runpassword"))
      Krikri::Vault.password = "runpassword"

      v = Hash(String, JSON::Any).new
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
      evaluator.evaluate(%(lookup('unvault', '#{path}'))).must_equal("top secret")

      File.delete(path)
    end
  end

  it "resolves lookup(...) followed by a filter chain, not swallowing the whole thing as one bare call" do
    # Real bug found alongside the env lookup above: `lookup('env',
    # 'VAULT_VERSION') | default('2.0.3', true)` - the naive `starts_with
    # ("lookup(") && ends_with(')')` check in evaluate_expr matched the
    # *whole* string (default(...)'s own closing paren satisfies
    # ends_with(')') too, not just lookup(...)'s), swallowing the entire
    # filter chain into evaluate_lookup as one garbled, unbalanced
    # argument before top_level_pipe?/evaluate_with_filter ever got a
    # chance to split it properly. An unset env var with no matching
    # default(..., true) call previously stayed the literal string
    # "undefined" (non-empty, so default()'s own falsy check never fired
    # even once reached) instead of "" (Ansible's own lookup('env',
    # ...) return for an unset var).
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate(%(lookup('env', 'CRYSTAL_ANSIBLE_SPEC_ENV_LOOKUP_TEST_2') | default('2.0.3', true))).must_equal("2.0.3")
  end

  it "applies a .method() chained directly onto lookup(...) with no | filter in between (round 199, bodsch.tomcat)" do
    # filter_chain_special_head's own `lookup(` branch assumed the call's
    # matching close paren was var_expr's LAST character - true when a
    # `|` filter follows (split_chain isolates the call before this
    # runs), false for a bare trailing method call with no `|` at all:
    # `lookup(...).splitlines()`'s own closing paren is what
    # ends_with?(')') actually matched, so the old slice produced a
    # garbled, unbalanced lookup() argument string.
    path = PluginSpecHelper.tmp_path("lookup_splitlines_test.txt")
    File.write(path, "line one\nline two\n")

    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('file', '#{path}').splitlines() | length)).must_equal("2")
    File.delete(path)
  end

  it "applies a .method() chained directly onto lookup(...) with no filter chain at all (a bare mustache)" do
    # Sibling bug to the one above, in evaluate_expr_bare_call's own
    # separate `lookup(` dispatch (reached when there's no `|` anywhere
    # in the expression) - bare_call? requires the lookup call's own
    # matching close paren to be the WHOLE expression's last character,
    # which a trailing `.splitlines()` breaks, so this fell through to a
    # plain variable-name lookup on the literal text and always resolved
    # "undefined".
    path = PluginSpecHelper.tmp_path("lookup_splitlines_bare_test.txt")
    File.write(path, "line one\nline two\n")

    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    result = evaluator.evaluate(%(lookup('file', '#{path}').splitlines()))
    JSON.parse(result).as_a.map(&.as_s).must_equal(["line one", "line two"])
    File.delete(path)
  end

  it "keeps JSON-looking scalar lookup text a string when a chained method applies (issue #3680)" do
    path = PluginSpecHelper.tmp_path("lookup_chained_json_text.txt")
    File.write(path, "true")

    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('file', '#{path}').upper())).must_equal("TRUE")
    evaluator.evaluate(%(lookup('file', '#{path}').upper() | lower)).must_equal("true")
    File.delete(path)
  end

  it "still routes lookup(...) | default(...) through the filter-chain dispatch, not the method-suffix one" do
    # Regression guard for the fix above: a bare mustache lookup(...)
    # whose "suffix" is actually a ` | filter` pipe, not a `.method()`
    # continuation, must still reach top_level_pipe?/split_chain
    # unchanged - the new lookup(...).method() dispatch only fires when
    # the text right after lookup(...)'s own closing paren is a literal
    # "." continuation.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('env', 'CRYSTAL_ANSIBLE_SPEC_ENV_LOOKUP_TEST_3') | default('2.0.3', true))).must_equal("2.0.3")
  end

  it "evaluates an else-less inline if as empty string when the condition is false" do
    # Real bug found benchmarking ansible-community.ansible-vault's own
    # `vault_version_release_site_suffix: "{{ '+ent' if vault_enterprise
    # }}{{ '.hsm' if vault_enterprise_hsm }}"` - Jinja2 renders the
    # missing else branch as "" (Undefined's default __str__), but this
    # fell through to plain variable lookup on the literal text `'+ent' if
    # vault_enterprise`, always resolving to "undefined".
    v = Hash(String, JSON::Any).new
    v["vault_enterprise"] = JSON::Any.new(false)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%('+ent' if vault_enterprise)).must_equal("")

    v["vault_enterprise"] = JSON::Any.new(true)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%('+ent' if vault_enterprise)).must_equal("+ent")
  end

  it "renders a ternary whose CHOSEN branch is undefined as the undefined sentinel, not the empty string" do
    # Differential-fuzz fix: `{{ missing_var if bool_true else 'x' }}`
    # rendered "" through the krikri-jinja render finalization (the
    # engine-first path's render! of a top-level Undefined) but the
    # "undefined" sentinel through JinjaRenderer#evaluate_value! (the
    # delegation path) - two wrong answers disagreeing with each other
    # (Ansible's StrictUndefined fails the task in either shape).
    # A bare undefined reference already gives "undefined" on both sides,
    # so the sentinel is the codebase's established convention. The
    # else-less ternary keeps its "" render (the next spec): there the
    # empty string is load-bearing for real roles.
    v = Hash(String, JSON::Any).new
    v["bool_true"] = JSON::Any.new(true)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("missing_var if bool_true else 'x'").must_equal("undefined")
    evaluator.evaluate("'a' if bool_true else missing_var").must_equal("a")
    evaluator.evaluate("missing_a if bool_false else missing_b").must_equal("undefined")
  end

  it "evaluates a scalar ternary branch once so a side-effecting lookup runs once" do
    # Real ansible-core 2.21.6 runs the chosen branch's pipe lookup once;
    # the old scalar ternary path rendered the expression through
    # render_via_jinja_value (container check) and then again through
    # render_via_jinja_text for the scalar result, running it twice
    # (issue #3678).
    dir = PluginSpecHelper.tmp_path("ternary_side_effect_spec")
    Dir.mkdir_p(dir)
    path = File.join(dir, "count")
    v = Hash(String, JSON::Any).new
    v["bool_true"] = JSON::Any.new(true)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(lookup('pipe', 'printf x >> #{path}; echo done') if bool_true else 'y')).must_equal("done")
    File.read(path).lines.size.must_equal(1)
  end

  it "resolves a ternary whose chosen branch is a filter chain producing an Array, as JSON not Python-repr" do
    # Real bug found via RedHatOfficial.rhel8_pci_dss's own "Set
    # gpgcheck=1 for each yum repo" loop source: `loop: "{{
    # repo_grep_results.stdout | regex_findall('(.+\.repo):\[(.+)\]\n?')
    # if repo_grep_results is not skipped else [] }}"`. The chosen
    # branch is a filter chain, not a scalar literal - #evaluate used
    # to stringify it through the engine's own Python-repr Finalizer
    # (single-quoted, e.g. "[['a.repo', 'sec1']]") instead of this
    # codebase's JSON-compact round-trip format, so
    # resolve_loop_template's own JSON.parse of the result failed and
    # the whole unparsed repr string became ONE loop item instead of
    # the real list - `item[0]` then indexed into a String, "'item[0]'
    # is undefined".
    v = Hash(String, JSON::Any).new
    v["haystack"] = JSON::Any.new("a.repo:[sec1]\nb.repo:[sec2]\n")
    v["cond"] = JSON::Any.new(true)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    result = evaluator.evaluate(%(haystack | regex_findall('(.+\\.repo):\\[(.+)\\]\\n?') if cond else []))
    JSON.parse(result).must_equal(JSON.parse(%([["a.repo","sec1"],["b.repo","sec2"]])))
  end

  it "resolves a ternary whose branches are bare boolean literals, not quoted strings" do
    # Real bug found benchmarking ansible-community.ansible-vault's own
    # `vault_tls_copy_keys: "{{ false if (vault_install_hashi_repo) else
    # true }}"` - the chosen branch's bare `true`/`false` text (as
    # opposed to a quoted string literal like '+ent') fell through to a
    # plain variable lookup on that literal identifier, always
    # "undefined" - which `| bool` downstream then treated as truthy
    # regardless of the actual condition.
    # Real Python/Jinja2 stringifies a bare boolean as "True"/"False"
    # (capitalized), not Crystal's lowercase "true"/"false" - verified
    # directly against real Python's own jinja2.Environment.
    v = Hash(String, JSON::Any).new
    v["vault_install_hashi_repo"] = JSON::Any.new(false)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("false if vault_install_hashi_repo else true").must_equal("True")

    v["vault_install_hashi_repo"] = JSON::Any.new(true)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("false if vault_install_hashi_repo else true").must_equal("False")
  end

  it "re-templates a filter chain's own head variable when its raw value is still unrendered Jinja" do
    # Real bug found benchmarking ansible-community.ansible-vault's own
    # `vault_tls_gossip: "{{ lookup('env', 'VAULT_TLS_GOSSIP') | default(
    # false, true) }}"` used later as `vault_tls_gossip | bool` - the
    # filter chain's own head-variable resolution (the plain-lookup
    # fallback in evaluate_with_filter) returned the raw, unrendered
    # template text unchanged, which is a non-empty string - so `| bool`
    # saw it as truthy regardless of what it actually rendered to.
    v = Hash(String, JSON::Any).new
    v["vault_tls_gossip"] = JSON::Any.new(%({{ lookup('env', 'CRYSTAL_ANSIBLE_SPEC_FILTER_ENV_TEST') | default(false, true) }}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("vault_tls_gossip | bool").must_equal("False")

    begin
      ENV["CRYSTAL_ANSIBLE_SPEC_FILTER_ENV_TEST"] = "true"
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
      evaluator.evaluate("vault_tls_gossip | bool").must_equal("True")
    ensure
      ENV.delete("CRYSTAL_ANSIBLE_SPEC_FILTER_ENV_TEST")
    end
  end

  it "concatenates operands with Jinja2's `~` string-concat operator" do
    # Real bug found benchmarking ansible-community.ansible-vault's own
    # `vault_version~('+ent' if vault_enterprise)` (a bare-`~`
    # concatenation whose right operand is itself a parenthesized,
    # else-less ternary) - `~` was entirely unimplemented anywhere in the
    # engine, so the whole expression fell through to a plain (always-
    # undefined) variable lookup on the literal text.
    v = Hash(String, JSON::Any).new
    v["vault_version"] = JSON::Any.new("2.0.3")
    v["vault_enterprise"] = JSON::Any.new(false)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("vault_version~('+ent' if vault_enterprise)").must_equal("2.0.3")

    v["vault_enterprise"] = JSON::Any.new(true)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("vault_version~('+ent' if vault_enterprise)").must_equal("2.0.3+ent")
  end

  it "renders a bare numeric literal, alone or as a filter chain's own head" do
    # Real bug found in the same investigation as the */÷ arithmetic fix
    # below: a bare numeric literal was never checked anywhere in this
    # dispatch chain on its own (only ever as an *operand* inside a
    # `+`/`-`/`*`/`/` expression) - `{{ 5 }}` alone, or `{{ 5.7 | int
    # }}` (a literal float piped straight into a filter, no variable or
    # arithmetic involved), both fell through to a plain variable-name
    # lookup on the literal digit text itself, always "undefined".
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate("5").must_equal("5")
    evaluator.evaluate("5.7").must_equal("5.7")
    evaluator.evaluate("5.7 | int").must_equal("5")
    evaluator.evaluate("(5.7) | int").must_equal("5")
  end

  it "evaluates *, /, and // arithmetic, matching Jinja2/Python semantics exactly" do
    # Real bug found benchmarking geerlingguy.swap's own check-size.yml:
    # `(swap_file_check.stat.size / 1024 / 1024) | int` (converting a
    # stat'd byte count to MB) - `*`/`/`/`//` were entirely unimplemented
    # anywhere in the engine (only `+`/`-`/`~` had top-level operator
    # support), so even a bare `{{ 10 / 2 }}` rendered the literal
    # string "undefined". The whole file-size comparison this feeds
    # always differed, deleting and recreating the swap file on every
    # single run instead of converging. Values verified directly against
    # real Python's own jinja2.Environment: `/` always produces a float
    # (true division, even when evenly divisible), `*` preserves int
    # when both operands are int, `//` floors to int, and `*`/`/` bind
    # tighter than `+`/`-` (`2 + 3 * 4` == 14, not 20).
    v = Hash(String, JSON::Any).new
    v["n"] = JSON::Any.new(268435456_i64)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate("10 / 2").must_equal("5.0")
    evaluator.evaluate("10 / 3").must_equal("3.3333333333333335")
    evaluator.evaluate("10 // 3").must_equal("3")
    evaluator.evaluate("10 * 2").must_equal("20")
    evaluator.evaluate("2.5 * 2").must_equal("5.0")
    evaluator.evaluate("2 + 3 * 4").must_equal("14")
    evaluator.evaluate("n / 1024 / 1024").must_equal("256.0")
  end

  it "evaluates % modulo (and str % args) at the same precedence as *, matching Jinja2/Python" do
    # Issue #967: eirikns.apt's own assert gates on
    # `apt_periodic_update_package_lists % 1 == 0`, and a bare `when:`/
    # `assert:` value only reaches this evaluator when its dispatch guard
    # recognizes an arithmetic operator - `%` was missing from both
    # split_top_level_mult_div and that guard, so the condition fell through
    # to the plain variable lookup, which reported the whole operand text
    # ("'apt_periodic_update_package_lists % 1' is undefined") and failed a
    # task ansible-playbook runs as ok. Values verified against
    # ansible-core 2.19: modulo keeps int for an int pair (float if either
    # side is float), floors like Python rather than taking Crystal's
    # remainder sign (`-7 % 3` is 2, `7 % -3` is -2), and shares `*`'s
    # precedence (`7 % 3 * 2` is 2, left to right). A str left operand is
    # Python's printf form.
    v = Hash(String, JSON::Any).new
    v["n"] = JSON::Any.new(4_i64)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate("17 % 5").must_equal("2")
    evaluator.evaluate("n % 2").must_equal("0")
    evaluator.evaluate("5.5 % 2").must_equal("1.5")
    evaluator.evaluate("7 % 3 * 2").must_equal("2")
    evaluator.evaluate("-7 % 3").must_equal("2")
    evaluator.evaluate("7 % -3").must_equal("-2")
    evaluator.evaluate("'%d items' % n").must_equal("4 items")
  end

  it "repeats strings/lists for Python-valid `*` pairs and raises on invalid ones" do
    # Differential-fuzz fix: combine_mult_div used to collapse every
    # non-numeric operand pair to JSON null (rendered as ""), so even the
    # VALID Python repeat shapes (`'-' * 40`, a Ansible idiom)
    # rendered empty while Ansible repeats them, and the invalid
    # ones (`str * list`, `str / float`) were silently answered where
    # Jinja2 raises TypeError and ansible-playbook fails the
    # task. Also fixed en route: split_top_level_mult_div discarded the
    # `//` operator step's own skip-ahead return value, splitting `//`
    # twice (parts ["10", "", "0"], ops ["//", "/"]) - the phantom empty
    # operand combined to null, silently papering over every `//` the
    # engine-first attempt didn't handle.
    v = Hash(String, JSON::Any).new
    v["str_plain"] = JSON::Any.new("ab")
    v["list_ints"] = JSON.parse(%([3, 1]))
    v["str_num"] = JSON::Any.new("17")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate("'ab' * 3").must_equal("ababab")
    evaluator.evaluate("3 * 'ab'").must_equal("ababab")
    evaluator.evaluate("'ab' * -1").must_equal("")
    evaluator.evaluate("list_ints * 2").must_equal("[3, 1, 3, 1]")
    evaluator.evaluate("2 * list_ints").must_equal("[3, 1, 3, 1]")

    assert_raises_message(Krikri::PlusMinusOperandError, /can't multiply sequence by non-int of type 'list'/) do
      evaluator.evaluate("str_plain * list_ints")
    end
    assert_raises_message(Krikri::PlusMinusOperandError, /can't multiply sequence by non-int of type 'float'/) do
      evaluator.evaluate("'ab' * 2.0")
    end
    assert_raises_message(Krikri::PlusMinusOperandError, /unsupported operand type\(s\) for \//) do
      evaluator.evaluate("str_num / 17.3")
    end
    # A MISSING operand is an undefined READ in real Jinja2 (Python never
    # runs the division), so ansible reports the name itself - live-verified
    # vs 2.21.6: `{{ missing_var / 2 }}` fails arg finalization with
    # "'missing_var' is undefined", not Python's operand TypeError
    # (issue #2512). This assertion pinned krikri's own operand-TypeError
    # wording before the fix.
    assert_raises_message(Krikri::UndefinedVariableError, /'missing_var' is undefined/) do
      evaluator.evaluate("missing_var / 2")
    end
  end

  it "raises on a unary minus over a missing or non-numeric operand" do
    # Differential-fuzz fix: `- missing_var` / `- 'abc'` / `- dict_var`
    # fell through to a plain variable lookup and silently rendered the
    # "undefined" sentinel where Jinja2/Ansible fails the task
    # (cannot negate / bad operand type for unary -). Numeric operands
    # keep negating; an operand shape the evaluator can't resolve
    # conservatively still falls back leniently instead of becoming a
    # spurious task failure.
    v = Hash(String, JSON::Any).new
    v["int_neg"] = JSON::Any.new(-7_i64)
    v["str_plain"] = JSON::Any.new("ab")
    v["dict_simple"] = JSON.parse(%({"a": 1}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate("- int_neg").must_equal("7")
    evaluator.evaluate("- (5)").must_equal("-5")

    assert_raises_message(Krikri::PlusMinusOperandError, /'missing_var' is undefined/) do
      evaluator.evaluate("- missing_var")
    end
    assert_raises_message(Krikri::PlusMinusOperandError, /bad operand type for unary -/) do
      evaluator.evaluate("- 'abc'")
    end
    assert_raises_message(Krikri::PlusMinusOperandError, /bad operand type for unary -/) do
      evaluator.evaluate("- dict_simple")
    end
  end

  it "raises on an out-of-range index in every operand position, not just a bare bracket" do
    # Differential-fuzz fix (krikri-jinja v0.4.22): the engine now raises
    # Jinja2's "list object has no element N" for an out-of-range
    # subscript, and every hand-rolled path that delegates to it must
    # propagate that instead of degrading to the lenient "undefined"
    # sentinel - a `~` operand, a filter-chain result's index, a lazy
    # generator's index, and a literal-array index all used to answer
    # leniently where Ansible fails the task.
    v = Hash(String, JSON::Any).new
    v["list_nested"] = JSON.parse(%([[1, 2], [3, 4]]))
    v["list_empty"] = JSON.parse(%([]))
    v["str_plain"] = JSON::Any.new("ab")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    assert_raises_message(Krikri::UndefinedVariableError, /has no (element|attribute) 9/) do
      evaluator.evaluate("(14 ~ list_nested[9]) | list")
    end
    assert_raises_message(Krikri::UndefinedVariableError, /has no (element|attribute) 0/) do
      evaluator.evaluate("(list_empty | unique)[0]")
    end
    assert_raises_message(Krikri::UndefinedVariableError, /has no (element|attribute) 1/) do
      evaluator.evaluate("[18.0][1]")
    end
    assert_raises_message(Krikri::UndefinedVariableError, /has no (element|attribute) 2/) do
      evaluator.evaluate("(list_empty | sort)[2]")
    end
  end

  it "raises the lazy-list wording for an index-0 miss a chain's method call trips over" do
    # Issue #2397 (simoncaron.traefik, --check): a check-mode-skipped
    # command's registered result carries an EMPTY stdout_lines, and the
    # chain that reads it runs a Python-style method call after the
    # subscript (`x.stdout_lines[0].split(" ")[1]`). The engine hands the
    # subscript miss to a chainable Undefined, so the METHOD call is what
    # raises ("is not callable") - not a bracket miss, which left the whole
    # chain degrading to the lenient "undefined" sentinel. Real's lazy list
    # raises on the subscript itself, before the method can run, so the
    # miss keeps bracket_index_failure_message's wording.
    v = Hash(String, JSON::Any).new
    v["cmd_result"] = JSON.parse(%({"stdout_lines": [], "stdout": ""}))
    v["traefik_version"] = JSON::Any.new("2.6.1")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    assert_raises_message(Krikri::UndefinedVariableError,
      /#{Regex.escape(Krikri::LAZY_TEMPLATE_LIST_TYPE)} object has no element 0/) do
      evaluator.evaluate(%(cmd_result.stdout_lines[0].split(" ")[1]))
    end
    # The when: clause around it fails with the same miss instead of
    # evaluating to a truthy comparison against the sentinel.
    assert_raises_message(Krikri::UndefinedVariableError,
      /#{Regex.escape(Krikri::LAZY_TEMPLATE_LIST_TYPE)} object has no element 0/) do
      Krikri::ConditionalEvaluator.evaluate(
        %(cmd_result.stdout_lines[0].split(" ")[1] != traefik_version), v, raise_undefined: true)
    end
  end

  it "coerces Bool operands to their Python int values in + arithmetic" do
    # Real bug found benchmarking galaxyproject.galaxy: its very first
    # task is `assert: that: "(galaxy_manage_clone + galaxy_manage_
    # download + galaxy_manage_existing) <= 1"` with three boolean role
    # defaults (yes/no/no). Real Python's bool is an int subclass, so
    # `True + False + False` is 1 and the assert passes; krikri's `+`
    # fell through to the string-concat fallback ("TrueFalseFalse") and
    # the assert failed before any real work ran. Fixed in BOTH
    # evaluators: the hand-rolled +/- combines (this file) and the
    # vendored the Jinja engine fork's Value#number?/as_number
    # (jinja_bool_arithmetic.cr - the parenthesized shape routes
    # through ExpressionEvaluator's engine-first leading-paren path).
    v = Hash(String, JSON::Any).new
    v["galaxy_manage_clone"] = JSON::Any.new(true)
    v["galaxy_manage_download"] = JSON::Any.new(false)
    v["galaxy_manage_existing"] = JSON::Any.new(false)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate("galaxy_manage_clone + galaxy_manage_download + galaxy_manage_existing").must_equal("1")
    evaluator.evaluate("true + true").must_equal("2")
    evaluator.evaluate("true - false").must_equal("1")
    evaluator.evaluate("false + false").must_equal("0")
    evaluator.evaluate("true * 2").must_equal("2")
    evaluator.evaluate("true * 2.5").must_equal("2.5")
    evaluator.evaluate("true + 1").must_equal("2")
  end

  it "passes the exact galaxyproject.galaxy mutual-exclusion assert shape" do
    # The role's own defaults/vars shape, evaluated both the way the
    # role writes it (parenthesized, via the engine-first leading-paren
    # path) and as a bare when:/assert: condition (ConditionalEvaluator).
    v = Hash(String, JSON::Any).new
    v["galaxy_manage_clone"] = JSON::Any.new(true)
    v["galaxy_manage_download"] = JSON::Any.new(false)
    v["galaxy_manage_existing"] = JSON::Any.new(false)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate("(galaxy_manage_clone + galaxy_manage_download + galaxy_manage_existing) <= 1").must_equal("True")
    evaluator.evaluate("(true + false + false) <= 1").must_equal("True")
    Krikri::ConditionalEvaluator.evaluate("(galaxy_manage_clone + galaxy_manage_download + galaxy_manage_existing) <= 1", v).must_equal(true)
    Krikri::ConditionalEvaluator.evaluate("galaxy_manage_clone - galaxy_manage_download == 1", v).must_equal(true)
  end

  it "keeps non-arithmetic Bool behavior (and/or/not, truthiness, equality)" do
    # Bool-as-int arithmetic is scoped to arithmetic operators; truthiness,
    # boolean logic and Bool-vs-Bool equality keep their own behavior.
    v = Hash(String, JSON::Any).new
    v["a"] = JSON::Any.new(true)
    v["b"] = JSON::Any.new(false)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate("a").must_equal("True")
    evaluator.evaluate("b").must_equal("False")
    evaluator.evaluate("a and b").must_equal("False")
    evaluator.evaluate("a or b").must_equal("True")
    evaluator.evaluate("not b").must_equal("True")
    evaluator.evaluate("a and not b").must_equal("True")
    evaluator.evaluate("a == true").must_equal("True")
    evaluator.evaluate("b == false").must_equal("True")
  end

  it "reports CPython's wording for integer floor division by zero" do
    # `10 // 0` used to render "" (a crash before that); real
    # ansible-core/Jinja2 raises ZeroDivisionError, which ansible wraps
    # as "Error rendering template: integer division or modulo by zero"
    # in the task-arg finalization chain (OT-012, live-verified 2.21.6).
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    err = assert_raises(Krikri::PlusMinusOperandError) { evaluator.evaluate("10 // 0") }
    err.message.must_equal("integer division or modulo by zero")
    err.template_text.must_equal("Error rendering template: integer division or modulo by zero")
  end

  it "renders Jinja number literals with exponents, underscores, and radix prefixes" do
    # Issue #3460's engine-first path accepts the full Jinja2 number
    # grammar; verified vs ansible-core 2.21.6: `{{ 1e10 }}` renders
    # 10000000000.0, `{{ 1_000 }}` renders 1000, and 0x/0o/0b radix
    # prefixes render their decimal values.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("1e10").must_equal("10000000000.0")
    evaluator.evaluate("1_000").must_equal("1000")
    evaluator.evaluate("0x1F").must_equal("31")
    evaluator.evaluate("0o17").must_equal("15")
    evaluator.evaluate("0b101").must_equal("5")
  end

  it "splits chained ternaries at the first else after if (right-associative)" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("'a' if false else 'b' if true else 'c'").must_equal("b")
    evaluator.evaluate("'a' if true else 'b' if false else 'c'").must_equal("a")
    evaluator.evaluate("'a' if false else 'b' if false else 'c'").must_equal("c")
  end

  describe "inline conditional soft-frame names (issue #3783)" do
    it "ignores an unknown name in the unselected arm" do
      v = Hash(String, JSON::Any).new
      v["x"] = JSON.parse("[1, 2]")
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
      evaluator.evaluate("'yes' if true else (x is nosuchtest)").must_equal("yes")
      evaluator.evaluate("'yes' if true else x | nosuchfilter").must_equal("yes")
    end

    it "words a reached test as a render-time failure" do
      v = Hash(String, JSON::Any).new
      v["x"] = JSON.parse("[1, 2]")
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
      err = assert_raises(Krikri::VariableSubstitutor::UnknownTestError) do
        evaluator.evaluate("'yes' if x is nosuchtest else 'no'")
      end
      err.message.must_equal("Error rendering template: No test named 'nosuchtest' found.")
    end

    it "words a reached filter as a render-time failure" do
      v = Hash(String, JSON::Any).new
      v["x"] = JSON.parse("[1, 2]")
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
      err = assert_raises(Krikri::VariableSubstitutor::TemplateRenderError) do
        evaluator.evaluate("'yes' if false else x | nosuchfilter")
      end
      err.message.must_equal("Error rendering template: No filter named 'nosuchfilter' found.")
    end
  end

  it "reports a string minus int as an operand error instead of answering from the fallback" do
    # Issue #3460: a real template error must surface, not degrade to a
    # hand-rolled answer. Verified vs ansible-core 2.21.6: `{{ 'a' - 1 }}`
    # fails the task with "unsupported operand type(s) for -: 'str' and
    # 'int'".
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::PlusMinusOperandError,
      /unsupported operand type\(s\) for -: 'str' and 'int'/) do
      evaluator.evaluate("'a' - 1")
    end
  end

  it "reports a filter failure on non-UTF-8 input instead of answering from the fallback" do
    # Issue #3460: a filter that ran and failed on the input (here the
    # regex engine's ArgumentError on invalid UTF-8, wrapped as a
    # FilterFailureError) is a real task failure real ansible reports,
    # not an engine-capability gap to answer leniently from the
    # hand-rolled fallback.
    v = Hash(String, JSON::Any).new
    v["bad"] = JSON::Any.new("\xff".dup)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises(Krikri::VariableSubstitutor::FilterEngine::FilterFailureError) do
      evaluator.evaluate("bad | regex_replace('\\xff', 'x')")
    end
  end

  it "reports a non-integer range argument as a template error, not a cast leak" do
    # Issue #3460 follow-up: `range('x')` reaches the hand-rolled
    # fallback on both origin/main and this branch, where `.as_i`
    # leaks a Crystal TypeCastError naming the cast site. Real
    # ansible-core 2.21.6 fails the task with "'str' object cannot be
    # interpreted as an integer", naming the argument's own type.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::UndefinedVariableError,
      /'str' object cannot be interpreted as an integer/) do
      evaluator.evaluate("range('x')")
    end
    assert_raises_message(Krikri::UndefinedVariableError,
      /'float' object cannot be interpreted as an integer/) do
      evaluator.evaluate("range(1.5)")
    end
    assert_raises_message(Krikri::UndefinedVariableError,
      /'NoneType' object cannot be interpreted as an integer/) do
      evaluator.evaluate("range(none)")
    end
    v["f"] = JSON::Any.new(1.5)
    v["l"] = JSON.parse("[1]")
    tagged = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::UndefinedVariableError,
      /'_AnsibleTaggedFloat' object cannot be interpreted as an integer/) do
      tagged.evaluate("range(f)")
    end
    assert_raises_message(Krikri::UndefinedVariableError,
      /'_AnsibleLazyTemplateList' object cannot be interpreted as an integer/) do
      tagged.evaluate("range(l)")
    end
  end

  it "evaluates a full boolean expression (is test, or, comparison) inside a plain {{ }} span" do
    # Real bug found benchmarking ansible-community.ansible-vault's own
    # `installation_required: "{{ vault_installation is failed or
    # installed_vault_version.stdout != vault_version~(...) }}"` -
    # ConditionalEvaluator (used for bare when:/failed_when:/assert
    # conditions) already understood `is failed`/`or`/comparisons, but
    # this evaluator (used for {{ }} spans, e.g. set_fact: values) had no
    # concept of any of the three - `is failed` alone rendered
    # "undefined", and the whole `or` expression fell through to a plain
    # (always-undefined) variable lookup on the literal text, which
    # formatted as truthy "True" regardless of the real values.
    v = Hash(String, JSON::Any).new
    v["result"] = JSON.parse(%({"failed": false}))
    v["a"] = JSON::Any.new("x")
    v["b"] = JSON::Any.new("x")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("result is failed or a != b").must_equal("False")

    v["b"] = JSON::Any.new("y")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("result is failed or a != b").must_equal("True")
  end

  it "treats a plain-value `or`/`and` as a value-selector, not a boolean coercion" do
    # Real bug found benchmarking robertdebock.users: `groups: "{{
    # user.groups | default([]) | join(',') or omit }}"` - since neither
    # operand is a boolean condition (no comparison/is-test), real
    # Jinja2's `or` must return the joined string itself when truthy,
    # not the literal text "True". The fix above only added boolean
    # coercion for genuine conditions; a plain "X or Y" previously still
    # rendered "True"/"False" regardless of X/Y's actual values -
    # `useradd: group 'True' does not exist` was the resulting failure.
    v = Hash(String, JSON::Any).new
    v["groups"] = JSON.parse(%(["ops", "sudo"]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("groups | join(',') or omit").must_equal("ops,sudo")

    v["groups"] = JSON.parse(%([]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("groups | join(',') or omit").must_equal(Krikri::OMIT_SENTINEL)

    v2 = Hash(String, JSON::Any).new
    evaluator2 = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v2)
    evaluator2.evaluate("'ops,sudo' or 'fallback'").must_equal("ops,sudo")
    evaluator2.evaluate("'' or 'fallback'").must_equal("fallback")
    evaluator2.evaluate("5 or 'fallback'").must_equal("5")
  end

  it "treats a plain-value `and` as a value-selector too" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("'first' and 'second'").must_equal("second")
    evaluator.evaluate("'' and 'second'").must_equal("")
  end

  it "resolves a dict.get() call whose key argument itself contains indexing" do
    # Real bug found benchmarking prometheus.prometheus.node_exporter's
    # own `_node_exporter_go_ansible_arch` default: `{'x86_64': 'amd64',
    # ...}.get(ansible_facts['architecture'], ansible_facts
    # ['architecture'])`. evaluate_bracket_or_dict_expr's own
    # `expr.includes?("[")` was a blunt any-position check - the `[`
    # nested inside .get()'s own argument wrongly routed the WHOLE
    # expression to indexed-access handling instead of the dotted
    # method-call dispatch its own top-level structure actually needs.
    v = Hash(String, JSON::Any).new
    v["ansible_facts"] = JSON.parse(%({"architecture": "x86_64"}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate(%({'x86_64': 'amd64'}.get(ansible_facts['architecture'], ansible_facts['architecture']))).must_equal("amd64")
  end

  it "evaluates dict(iterable) positional form" do
    # dict(raw.splitlines() | ... ) builds a dict from a positional
    # iterable of [key, value] pairs, matching ansible.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(dict([['a', 1], ['b', 2]]))).must_equal(%({"a":1,"b":2}))
    evaluator.evaluate(%(dict({'x': 'y'}))).must_equal(%({"x":"y"}))
  end

  it "renders to_datetime(...) subtraction's .days attribute through the Jinja engine" do
    # A leading-paren expression routes to the Jinja engine first, where Time
    # arithmetic plus the Ansible-specific to_datetime filter yields
    # .days, matching `(a | to_datetime - b | to_datetime).days`.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(
      %(( 'Jan 02, 2024' | to_datetime('%b %d, %Y') - 'Jan 01, 2024' | to_datetime('%b %d, %Y') ).days)
    ).must_equal("1")
  end

  it "preserves bool and None types through parenthesized filter operands" do
    # Real ansible fails `((true) | length)` with the length filter's Python
    # TypeError for bool (and NoneType for `(None)`); rendering the inner
    # literal to text first turned True/None into 4-/5-character strings.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.length' failed: object of type 'bool' has no len()") do
      evaluator.evaluate("((true) | length)")
    end
    assert_raises_message(Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.length' failed: object of type 'bool' has no len()") do
      evaluator.evaluate("((false) | length)")
    end
    assert_raises_message(Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.length' failed: object of type 'NoneType' has no len()") do
      evaluator.evaluate("((None) | length)")
    end
    evaluator.evaluate("('7') | length").must_equal("1")
    evaluator.evaluate("('True') | length").must_equal("4")
  end

  it "walks a chained numeric dot-index (.0.0) into a parenthesized filter result" do
    # Real bug found benchmarking xolyu.mariadb (round 813338): its own
    # tasks/main.yml computes `mariadb_version.major`/`.minor`/`.build`
    # via `( item | regex_findall(_regex_ver_components) ).0.0` (and
    # `.0.1`/`.0.2`) - Ansible resolves "10"/"6"/"12" from a
    # version string like "10.6.12-MariaDB". the Jinja engine handles a SINGLE
    # dotted level on a paren-wrapped result natively, but raises on
    # `regex_findall` (a filter it doesn't implement), forcing the
    # whole leading-paren expression into ExpressionEvaluator's own
    # `walk` fallback - whose `'.'` case only understood Hash key
    # lookup, with no Array branch at all (unlike the already-correct
    # `apply_dotted_parts` used elsewhere). A SECOND chained dotted
    # level landing there silently returned "undefined" instead of
    # indexing into the nested list `regex_findall` returns.
    v = Hash(String, JSON::Any).new
    v["item"] = JSON::Any.new("10.6.12-MariaDB")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate(
      %(( item | regex_findall('(\\d+)\\.(\\d+)\\.(\\d+)-MariaDB') ).0.0)
    ).must_equal("10")
    evaluator.evaluate(
      %(( item | regex_findall('(\\d+)\\.(\\d+)\\.(\\d+)-MariaDB') ).0.1)
    ).must_equal("6")
    evaluator.evaluate(
      %(( item | regex_findall('(\\d+)\\.(\\d+)\\.(\\d+)-MariaDB') ).0.2)
    ).must_equal("12")
  end

  it "compares a dotted operand against a `~`-concatenated one, full ansible-vault expression" do
    # End-to-end regression for the exact expression benchmarked from
    # ansible-community.ansible-vault's own "Compute if installation is
    # required" task: `installed_vault_version.stdout != vault_version~
    # ('+ent' if vault_enterprise)`. Comparison operators must be
    # detected (has_comparison?) before the `~` split ever runs, or the
    # whole thing gets sliced on `~` first instead of `!=` - covering the
    # dispatch-order interaction directly, on top of the narrower
    # ComparisonEvaluator-only and ExpressionEvaluator-only specs above.
    v = Hash(String, JSON::Any).new
    v["installed_vault_version"] = JSON.parse(%({"stdout": "2.0.3"}))
    v["vault_version"] = JSON::Any.new("2.0.3")
    v["vault_enterprise"] = JSON::Any.new(false)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("installed_vault_version.stdout != vault_version~('+ent' if vault_enterprise)").must_equal("False")
  end

  it "evaluates a bare quoted string literal with no filter/operator at all" do
    # Real bug found benchmarking cloudalchemy.prometheus: a bare
    # literal containing a `.` (routine for a URL or IP address -
    # `lookup('url', '...' + version + '...')`'s own URL argument, once
    # split out and re-evaluated as its own operand) fell through to
    # the `expr.includes?(".")` dotted-lookup branch, which treated the
    # literal text - quotes included - as a dotted variable PATH rather
    # than a plain string value, always undefined. No prior spec covered
    # a bare `{{ '...' }}` span with no `|`/ternary/operator at all.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%('http://127.0.0.1:8080/some.file.txt')).must_equal("http://127.0.0.1:8080/some.file.txt")
  end

  it "does not mistake a `+` chain starting and ending in quotes for one bare literal" do
    # Real regression introduced fixing the bug above: the bare-literal
    # check used #quoted_string_literal (first/last char only), which
    # also matches `'a' + var + 'b'` - both ends are quotes too, just not
    # the SAME literal. Caught immediately via cloudalchemy.prometheus's
    # own `lookup('url', 'https://...v' + prometheus_version + '/...',
    # wantlist=True)` - the URL argument gets re-evaluated as its own
    # bare operand, and the naive check stripped only the outer quotes,
    # leaving " + prometheus_version + " as literal garbage text in the
    # middle of the "URL".
    v = Hash(String, JSON::Any).new
    v["prometheus_version"] = JSON::Any.new("2.27.0")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%('https://example.com/v' + prometheus_version + '/sums.txt')).must_equal("https://example.com/v2.27.0/sums.txt")
  end

  it "routes a slice with both bounds present to ArraySlicer, not just an empty-bound slice" do
    # Real bug found probing whether the `[`-dispatch branch was safe to
    # converge to engine-first as part of the dual-evaluator convergence: the slice-detection
    # check was `expr.includes?("[:") || expr.includes?(":]")`, which
    # only matches an EMPTY start or end (`items[:3]`, `items[2:]`) -
    # `items[1:3]` (both bounds present) has neither literal substring
    # (a digit sits between `[`/`:` and between `:`/`]`), so it fell
    # through to `@lookup.indexed`, which has no slice handling at all,
    # always resolving to "undefined" even though `ArraySlicer#slice`
    # itself handles this exact input correctly when called directly.
    v = Hash(String, JSON::Any).new
    v["items"] = JSON.parse(%(["a", "b", "c", "d"]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("items[1:3]").must_equal(%(["b","c"]))
    evaluator.evaluate("items[:2]").must_equal(%(["a","b"]))
    evaluator.evaluate("items[2:]").must_equal(%(["c","d"]))
  end

  it "raises on a literal-array slice with a non-integer bound instead of reparsing it as a literal" do
    # Real ansible evaluates `[1,2,3][ns:]` as a slice with a string bound
    # and fails the task with Python's TypeError; parse_literal_array
    # previously swallowed the engine failure and returned [1, 2, null].
    v = Hash(String, JSON::Any).new
    v["ns"] = JSON::Any.new("2")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::RenderExpressionError,
      "slice indices must be integers or None or have an __index__ method") do
      evaluator.evaluate("[1,2,3][ns:]")
    end
  end

  it "re-templates a dotted-access BASE whose the Jinja engine lookup returns nil (not just on the Jinja engine exception)" do
    # Real bug found benchmarking robertdebock.spamassassin: `vars/
    # main.yml`'s own `spamassassin_service: "{{ _spamassassin_service[
    # ansible_facts['os_family'] ~ '-' ~ ansible_facts[
    # 'distribution_major_version']] | default(...) }}"` stores itself
    # as unrendered `{{ }}` text (a role default computed from a
    # dict-index-with-fallback chain) - `{{ spamassassin_service }}`
    # alone rendered fine (the outer multi-pass re-templating loop in
    # VariableSubstitutor#substitute catches a bare leftover "{{"), but
    # `{{ spamassassin_service.name }}` resolved to the literal string
    # "undefined" instead of "spamassassin". Root cause: the dotted-
    # access dispatch tries the Jinja engine first, and the engine's own vars are
    # never re-templated - attribute access on the raw `{{ }}` string
    # fails to the engine's Undefined (not an exception), so `render_via_
    # jinja_value` returned a quiet `nil` - the fallback to `@lookup.
    # nested` (which already had the correct re-templating fix) only
    # ever ran on an actual *exception*, never on this quiet nil.
    v = Hash(String, JSON::Any).new
    v["inner_dict"] = JSON.parse(%({"name":"spamassassin","state":"started"}))
    v["outer_var"] = JSON::Any.new("{{ inner_dict }}")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("outer_var").must_equal(%({"name":"spamassassin","state":"started"}))
    evaluator.evaluate("outer_var.name").must_equal("spamassassin")
  end

  describe "process-wide dispatch-shape cache" do
    # The dispatch shape of a literal expression is cached process-wide
    # by expr text; the same text evaluated on different evaluator
    # instances with different vars must still give each its own result.
    it "evaluates the same literal ternary text correctly across different ExpressionEvaluator instances/values" do
      first = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any){"flag" => JSON::Any.new(true)})
      second = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any){"flag" => JSON::Any.new(false)})

      first.evaluate("'yes' if flag else 'no'").must_equal("yes")
      second.evaluate("'yes' if flag else 'no'").must_equal("no")
      # Re-check the first AFTER the second ran, on the identical literal
      # text - a cache keyed on the wrong thing (e.g. a memoized RESULT
      # rather than just "this text has ternary shape") would show the
      # second instance's answer bleeding into the first here.
      first.evaluate("'yes' if flag else 'no'").must_equal("yes")
    end

    it "evaluates the same literal else-less-ternary text correctly across different values" do
      first = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any){"flag" => JSON::Any.new(true)})
      second = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any){"flag" => JSON::Any.new(false)})

      first.evaluate("'shown' if flag").must_equal("shown")
      second.evaluate("'shown' if flag").must_equal("")
    end

    it "evaluates the same literal boolean-logic text correctly across different values" do
      first = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any){"a" => JSON::Any.new(true), "b" => JSON::Any.new(false)})
      second = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any){"a" => JSON::Any.new(false), "b" => JSON::Any.new(false)})

      first.evaluate("a or b").must_equal("True")
      second.evaluate("a or b").must_equal("False")
    end

    it "still falls through to the plain evaluator for text that has no top-level ternary/boolean-logic shape at all" do
      # A cached "no match" (nil/false) result is the common case - most
      # `{{ }}` bodies aren't ternaries or boolean-logic expressions -
      # and is exactly the case a naive `||=`-based cache would fail to
      # memoize at all (nil looks like "not cached yet" to `||=`),
      # silently defeating most of the point of caching. Evaluated twice
      # to exercise both the cache-miss (first call) and cache-hit
      # (second call) path for the SAME "no match" text.
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any){"x" => JSON::Any.new(5_i64)})
      evaluator.evaluate("x + 1").must_equal("6")
      evaluator.evaluate("x + 1").must_equal("6")
    end
  end

  describe "native-typing indirection comparisons" do
    # A bare `{{ other_var }}` indirection keeps other_var's native YAML
    # type (int stays int, quoted string stays string) in comparisons,
    # matching ansible (see jinja_renderer.cr).
    it "treats a bare-indirected variable's underlying YAML int as a real int in ==" do
      v = Hash(String, JSON::Any).new
      v["java_default_version"] = JSON::Any.new(8_i64)
      v["java_version"] = JSON::Any.new("{{ java_default_version }}")
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

      evaluator.evaluate("java_version == 8").must_equal("True")
      evaluator.evaluate("java_version != 8").must_equal("False")
    end

    # The narrow fix must not regress the case it was explicitly built
    # around NOT breaking: buluma.bind's own `bind_python_version: "{{
    # bind_default_python_version }}"` where the referenced var is the
    # quoted YAML STRING "3" - `(bind_python_version == '3')` must stay
    # True (Ansible: string stays a string through the
    # indirection, same value on both sides of ==).
    it "still gets buluma.bind's quoted-string indirection idiom right (regression guard)" do
      v = Hash(String, JSON::Any).new
      v["bind_default_python_version"] = JSON::Any.new("3")
      v["bind_python_version"] = JSON::Any.new("{{ bind_default_python_version }}")
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

      evaluator.evaluate("bind_python_version == '3'").must_equal("True")
    end

    it "leaves a DIRECT (non-indirected) int/string comparison untouched" do
      v = Hash(String, JSON::Any).new
      v["n"] = JSON::Any.new(8_i64)
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

      evaluator.evaluate("n == 8").must_equal("True")
    end
  end

  describe "+ concatenation of a list whose own elements need recursive re-rendering" do
    # Real bug found via a live confirm-phase round against jtyr.motd on
    # a real host: `motd_info: "{{ motd_info__default + motd_info__
    # custom }}"` - `motd_info__default`'s own list items are dicts
    # whose VALUES are each a further `{{ some_fact }}`-style
    # indirection. resolve_plus_operand's plain-lookup fallback
    # (retemplated_lookup_value) only re-rendered a resolved value that
    # was itself a bare String - an Array/Hash containing nested
    # unrendered String values passed straight through unchanged, so
    # the concatenated list kept literal "{{ some_fact }}" text in
    # every dict value instead of the real fact, with no error at all.
    it "re-renders nested template values inside list items resolved through a bare `+` operand" do
      v = Hash(String, JSON::Any).new
      v["hostname_fact"] = JSON::Any.new("myhost")
      v["list_a"] = JSON.parse(%([{"FQDN": "{{ hostname_fact }}"}]))
      v["list_b"] = JSON.parse(%([]))
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

      evaluator.evaluate("(list_a + list_b)[0].FQDN").must_equal("myhost")
    end
  end

  describe "+ accumulator appending a DICT literal (`default([]) + [{...}]`)" do
    # Real bug found via round 601558 against diodonfrost.p10k: its
    # `Extract only 'name', 'home' and 'group' fields from users
    # information` task accumulates a fact across loop iterations -
    # `p10k_users_information: "{{ p10k_users_information | default([])
    # + [{'name': item['name'], 'home': item['home'], 'group': item[
    # 'group']}] }}"` - the classic "grow a list of dicts" pattern.
    # resolve_plus_operand_literal (the `+`-operand dispatch) knew
    # quoted/numeric/bool literals and ARRAY literals but never dict
    # literals, so the `{'name': ..., ...}` element fell through to a
    # plain variable-name lookup, which cannot resolve it - every
    # accumulated element silently became null, and the next task's
    # `item['home']` failed with "'item['home']' is undefined". The
    # dict-literal handling already existed for TOP-LEVEL dict
    # expressions (evaluate_dict_literal); it just was never wired into
    # the `+`-operand path.
    it "resolves a dict-literal element inside a `+`-appended list literal to a real dict" do
      v = Hash(String, JSON::Any).new
      v["item"] = JSON.parse(%({"name": "root", "home": "/root", "group": 0}))
      v["p10k_users_information"] = JSON.parse(%([]))
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

      rendered = evaluator
        .evaluate("p10k_users_information | default([]) + [{'name': item['name'], 'home': item['home'], 'group': item['group']}]")

      rendered.must_equal(%([{"name":"root","home":"/root","group":0}]))
    end

    it "accumulates a list of dicts across loop iterations holding real dicts, not null" do
      v = Hash(String, JSON::Any).new
      v["p10k_users_register.results"] = JSON.parse(%([
        {"name": "root", "home": "/root", "group": 0},
        {"name": "deploy", "home": "/home/deploy", "group": 1000}
      ]))

      v["p10k_users_information"] = JSON.parse(%([]))
      2.times do |i|
        v["item"] = v["p10k_users_register.results"].as_a[i]
        v["p10k_users_information"] = JSON.parse(Krikri::VariableSubstitutor::ExpressionEvaluator.new(v).evaluate(
          "p10k_users_information | default([]) + [{'name': item['name'], 'home': item['home'], 'group': item['group']}]"
        ))
      end

      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
      evaluator.evaluate("p10k_users_information[0]['home']").must_equal("/root")
      evaluator.evaluate("p10k_users_information[1]['home']").must_equal("/home/deploy")
      evaluator.evaluate("p10k_users_information[1]['name']").must_equal("deploy")
    end
  end

  # Strict +/- operand classes: Ansible hard-fails the task on every one
  # of these (live-verified against ansible-core 2.19.11).
  describe "strict +/- operand classes (raise like Ansible)" do
    private def evaluator
      v = Hash(String, JSON::Any).new
      v["host"] = JSON::Any.new("web1")
      v["port"] = JSON::Any.new(8080_i64)
      v["null_var"] = JSON::Any.new(nil)
      v["list1"] = JSON.parse(%([1, 2]))
      v["d1"] = JSON.parse(%({"a": 1}))
      v["omit_var"] = JSON::Any.new("{{ omit }}")
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    end

    it "raises on a genuinely missing left operand of `+`" do
      assert_raises_message(Krikri::PlusMinusOperandError, "'missing_var' is undefined") do
        evaluator.evaluate("missing_var + host")
      end
    end

    it "raises on a genuinely MISSING right operand of `-`" do
      assert_raises_message(Krikri::PlusMinusOperandError, "'missing_var' is undefined") do
        evaluator.evaluate("port - missing_var")
      end
    end

    it "reports a later operand's own failure ahead of a bare-undefined left `+` operand" do
      # Jinja/Python evaluates `+` operands left to right but defers a
      # bare-undefined operand's failure to the point the operator is
      # applied - so a later operand whose own evaluation already fails
      # raises first. geerlingguy.moodle's
      # `moodle_instance: "{{ moodle_web_domain + ('' if moodle_web_path
      # == '' else '-' + moodle_web_path) }}"` with both vars undefined:
      # Ansible names `moodle_web_path`, krikri named `moodle_web_domain`
      # (issue #512). Two bare undefineds still report the leftmost one.
      assert_raises_message(Krikri::PlusMinusOperandError, /'b_undef' is undefined/) do
        evaluator.evaluate("a_undef + ('' if b_undef == '' else '-' + b_undef)")
      end
      assert_raises_message(Krikri::PlusMinusOperandError, /'a_undef' is undefined/) do
        evaluator.evaluate("a_undef + 'x'")
      end
    end

    it "raises on a defined-null LEFT operand of `+`" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for +: 'NoneType' and 'str'") do
        evaluator.evaluate("null_var + host")
      end
    end

    it "raises on a defined-null RIGHT operand of `+` (str-concat wording)" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        %(can only concatenate str (not "NoneType") to str)) do
        evaluator.evaluate("host + null_var")
      end
    end

    it "raises on an `omit` operand of `+` (Ansible's `_OmitType` concat wording, right-hand)" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        %(can only concatenate str (not "_OmitType") to str)) do
        evaluator.evaluate("host + omit")
      end
    end

    it "raises on a var whose own value renders to `omit` (nested sentinel, same wording)" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        %(can only concatenate str (not "_OmitType") to str)) do
        evaluator.evaluate("host + omit_var")
      end
    end

    it "raises on a defined-null operand of `-`" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for -: 'NoneType' and 'str'") do
        evaluator.evaluate("null_var - host")
      end
    end

    it "raises on list + non-list (list concat with int)" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        %(can only concatenate list (not "int") to list)) do
        evaluator.evaluate("list1 + 3")
      end
    end

    it "raises on str + list" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        %(can only concatenate str (not "list") to str)) do
        evaluator.evaluate("host + list1")
      end
    end

    it "raises on dict + dict" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for +: 'dict' and 'dict'") do
        evaluator.evaluate("d1 + d1")
      end
    end

    it "raises on list - non-list (list minus int)" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for -: 'list' and 'int'") do
        evaluator.evaluate("list1 - 3")
      end
    end

    it "raises through the engine-first path too (the strict gate runs before the Jinja engine)" do
      # the Jinja engine itself is lenient on every class above (it stringifies
      # Undefined as "", None as its repr, and APPENDS for list + int) -
      # only the pre-the Jinja engine strict gate makes these fail.
      assert_raises(Krikri::PlusMinusOperandError) do
        evaluator.evaluate("host + null_var")
      end
    end
    it "raises `UndefinedMarker` concat wording for a method call on a None-valued `+` operand" do
      # Ansible 2.19 never runs a method on a None-valued variable - the
      # call short-circuits to an UndefinedMarker, so the `+` names
      # UndefinedMarker rather than NoneType (inofix.yapkg issue #531:
      # `yapkg_names: '{{ yapkg__names | list +
      # yapkg_list.rstrip(";").split(";") }}'` with `yapkg_list` rendered
      # empty by a `{% for %}` over an empty list).
      assert_raises_message(Krikri::PlusMinusOperandError,
        %(can only concatenate list (not "UndefinedMarker") to list)) do
        evaluator.evaluate("list1 + null_var.rstrip(';').split(';')")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        %(can only concatenate str (not "UndefinedMarker") to str)) do
        evaluator.evaluate("host + null_var.rstrip(';')")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for -: 'UndefinedMarker' and 'int'") do
        evaluator.evaluate("null_var.rstrip(';') - 1")
      end
    end

    it "still reports a genuinely undefined HEAD of a method-call `+` operand as undefined" do
      # The UndefinedMarker treatment only applies when the method-call
      # chain's head variable IS defined (a None receiver) - a missing
      # head keeps the plain strict-undefined failure.
      assert_raises_message(Krikri::PlusMinusOperandError, "'undef_head' is undefined") do
        evaluator.evaluate("list1 + undef_head.rstrip(';').split(';')")
      end
    end
  end

  # Filter precedence inside binary-operator operands: `|` binds TIGHTER
  # than `+`/`-`/`~`/`*`, so each operand's own filter chain applies BEFORE
  # the operator combines - and the operand must reach the combine with its
  # FILTERED type intact (`v|string` on a float var is the string "4.0",
  # not the float the old stringify-then-JSON.parse round trip turned it
  # into). Found via mrlesmithjr.mongodb round 981080:
  # `{{ 'https://x/server-' + v|string + '.asc' }}` hard-failed "can only
  # concatenate str (not \"float\") to str" where Ansible
  # concatenated. All values here live-verified against local
  # ansible-playbook.
  describe "filter precedence inside binary-operator operands" do
    private def evaluator
      v = Hash(String, JSON::Any).new
      v["v"] = JSON::Any.new(4.0)
      v["n"] = JSON::Any.new("2")
      v["lst"] = JSON.parse(%(["A", "B"]))
      v["mtch"] = JSON::Any.new("a+b")
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    end

    it "concatenates a filtered float operand as its filtered STRING result" do
      evaluator.evaluate("'a' + v|string").must_equal("a4.0")
      evaluator.evaluate("'https://x/server-' + v|string + '.asc'")
        .must_equal("https://x/server-4.0.asc")
    end

    it "keeps the filtered type through a parenthesized operand too" do
      evaluator.evaluate("'a' + (v|string) + 'b'").must_equal("a4.0b")
    end

    it "adds a filtered numeric operand numerically" do
      evaluator.evaluate("v|int + 1").must_equal("5")
      evaluator.evaluate("1 + v|float").must_equal("5.0")
      evaluator.evaluate("lst|length + 1").must_equal("3")
      evaluator.evaluate("n|int * 3").must_equal("6")
    end

    it "still raises str + int on a FILTERED non-string operand (type comes from the filter, not the var)" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        %(can only concatenate str (not "int") to str)) do
        evaluator.evaluate("'a' + v|int")
      end
    end

    it "tilde-concatenates filtered operands" do
      evaluator.evaluate("'a' ~ v|string ~ 'b'").must_equal("a4.0b")
    end

    it "concatenates a filtered string operand mid-chain" do
      evaluator.evaluate("v|string + 'x'").must_equal("4.0x")
    end

    it "filters with operator-bearing quoted arguments stay intact" do
      evaluator.evaluate("'a+b' | replace('+', '-')").must_equal("a-b")
      evaluator.evaluate("mtch | replace('+', ' AND ')").must_equal("a AND b")
      evaluator.evaluate("x|default('a' + 'b')").must_equal("ab")
    end

    it "fails on an undefined filter-chain operand exactly like Ansible" do
      assert_raises_message(Krikri::PlusMinusOperandError, "'undef_var' is undefined") do
        evaluator.evaluate("'a' + undef_var|string")
      end
    end

    it "still allows an undefined-tolerant first filter to consume the undefined" do
      evaluator.evaluate("'a' + undef_var|default('b')").must_equal("ab")
    end

    it "raises `_OmitType` unsupported-operand wording for omit on the LEFT of `+`" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for +: '_OmitType' and 'str'") do
        evaluator.evaluate("omit + 'a'")
      end
    end

    it "raises `_OmitType` concat wording for omit on the RIGHT of a list `+`" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        %(can only concatenate list (not "_OmitType") to list)) do
        evaluator.evaluate("lst + omit")
      end
    end

    it "raises `_OmitType` unsupported wording for numeric + omit and - omit (both sides)" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for +: 'int' and '_OmitType'") do
        evaluator.evaluate("1 + omit")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for -: '_OmitType' and 'int'") do
        evaluator.evaluate("omit - 1")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for -: 'int' and '_OmitType'") do
        evaluator.evaluate("1 - omit")
      end
    end

    it "formats omit with percent and keeps real multiply/power wordings" do
      evaluator.evaluate("'%s' % omit").must_equal("<<Omit>>")
      evaluator.evaluate("'%r' % omit").must_equal("<<Omit>>")
      assert_raises_message(Krikri::PlusMinusOperandError,
        "can't multiply sequence by non-int of type '_OmitType'") do
        evaluator.evaluate("'ab' * omit")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "can't multiply sequence by non-int of type '_OmitType'") do
        evaluator.evaluate("omit * 'ab'")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for ** or pow(): '_OmitType' and 'int'") do
        evaluator.evaluate("omit ** 2")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for ** or pow(): 'int' and '_OmitType'") do
        evaluator.evaluate("2 ** omit")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for *: '_OmitType' and 'int'") do
        evaluator.evaluate("omit * 2")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for *: 'int' and '_OmitType'") do
        evaluator.evaluate("2 * omit")
      end
    end

    it "names Markup and datatagged operands in omit binary-op errors" do
      # ansible-core 2.21.6: markupsafe's Markup arithmetic returns
      # NotImplemented for _OmitType, so CPython keeps the generic wording
      # and names Markup; playbook-sourced vars keep their datatag/lazy class.
      v = Hash(String, JSON::Any).new
      v["mystr"] = JSON::Any.new("s")
      v["myint"] = JSON::Any.new(1_i64)
      v["mydict"] = JSON.parse(%({"a": 1}))
      ev = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for +: 'Markup' and '_OmitType'") do
        ev.evaluate("('a' | safe) + omit")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for +: '_OmitType' and 'Markup'") do
        ev.evaluate("omit + ('a' | safe)")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for +: '_OmitType' and '_AnsibleTaggedStr'") do
        ev.evaluate("omit + mystr")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for *: '_OmitType' and '_AnsibleTaggedInt'") do
        ev.evaluate("omit * myint")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for +: '_OmitType' and '_AnsibleLazyTemplateDict'") do
        ev.evaluate("omit + mydict")
      end
    end
  end

  # issue #2512 (elan.opencast_repository): `'%02d' % (missing | int)` is
  # delegated to krikri-jinja first, which fails on the undefined read the
  # way real Jinja2's `int` filter does (do_int only traps TypeError/
  # ValueError; `int(Undefined)` raises UndefinedError). The delegation's
  # rescue used to treat that as an engine-capability gap and re-evaluate
  # on the lenient hand-rolled path, where the missing name is nil, `int`
  # answers its 0 default and the hand-rolled `%` (numeric modulo only)
  # failed as "unsupported operand type(s) for %: 'str' and 'int'" -
  # ansible names the variable instead.
  describe "undefined reads inside a `%` expression" do
    private def evaluator
      v = Hash(String, JSON::Any).new
      v["v"] = JSON::Any.new(4.0)
      Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    end

    it "names the undefined variable instead of reporting the operand TypeError" do
      assert_raises_message(Krikri::UndefinedVariableError, /'undef_var' is undefined/) do
        evaluator.evaluate("'%02d' % (undef_var | int)")
      end
      assert_raises_message(Krikri::UndefinedVariableError, /'undef_var' is undefined/) do
        evaluator.evaluate("7 % undef_var")
      end
    end

    it "still renders a defined operand through Python's str-int formatting" do
      evaluator.evaluate("'%02d' % (v | int)").must_equal("04")
    end
  end

  describe "valid +/- shapes still succeed alongside the strict operand classes" do
    private def evaluator
      v = Hash(String, JSON::Any).new
      v["host"] = JSON::Any.new("web1")
      v["port"] = JSON::Any.new(8080_i64)
      v["list1"] = JSON.parse(%(["a"]))
      v["list2"] = JSON.parse(%(["b"]))
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    end

    it "adds int + float numerically through the fallback combine (Jinja parity)" do
      evaluator.evaluate("8080 + 2.5").must_equal("8082.5")
    end

    it "keeps str + str, list + list, and int + int working" do
      evaluator.evaluate("host + '.example.com'").must_equal("web1.example.com")
      evaluator.evaluate("list1 + list2").must_equal(%(["a","b"]))
      evaluator.evaluate("port + 10").must_equal("8090")
    end

    it "keeps `~` LENIENT on a missing operand (deliberate scope boundary: strictness is +/- only)" do
      evaluator.evaluate("missing_var ~ host").must_equal("web1")
    end
  end

  describe "marked bigint arithmetic (issue #3529)" do
    private def evaluator
      v = Hash(String, JSON::Any).new
      v["big"] = JSON::Any.new(Krikri.bigint_sentinel("999999999999999999999999"))
      Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    end

    it "keeps int arithmetic exact instead of routing through float" do
      evaluator.evaluate("big + 1").must_equal("1000000000000000000000000")
      evaluator.evaluate("1 + big").must_equal("1000000000000000000000000")
      evaluator.evaluate("big - 1").must_equal("999999999999999999999998")
      evaluator.evaluate("1 - big").must_equal("-999999999999999999999998")
      evaluator.evaluate("big * 2").must_equal("1999999999999999999999998")
      evaluator.evaluate("big + big").must_equal("1999999999999999999999998")
      evaluator.evaluate("big // 2").must_equal("499999999999999999999999")
      evaluator.evaluate("big % 7").must_equal("0")
      evaluator.evaluate("-big").must_equal("-999999999999999999999999")
    end

    it "promotes through float when a float participates, in either operand order" do
      evaluator.evaluate("big + 1.5").must_equal("1e+24")
      evaluator.evaluate("1.5 + big").must_equal("1e+24")
      evaluator.evaluate("big - 1.5").must_equal("1e+24")
      evaluator.evaluate("1.5 - big").must_equal("-1e+24")
      evaluator.evaluate("big * 1.5").must_equal("1.5e+24")
      evaluator.evaluate("big / 2").must_equal("5e+23")
      evaluator.evaluate("2 / big").must_equal("2.0000000000000002e-24")
      evaluator.evaluate("big // 2.0").must_equal("5e+23")
      evaluator.evaluate("1.5 // big").must_equal("0.0")
      evaluator.evaluate("big % 2.5").must_equal("1.5")
      evaluator.evaluate("5.5 % big").must_equal("5.5")
    end

    it "keeps bool arithmetic on the plain int path (true + 1 is 2, not 2.0)" do
      evaluator.evaluate("true + 1").must_equal("2")
      evaluator.evaluate("big + true").must_equal("1000000000000000000000000")
      evaluator.evaluate("true + big").must_equal("1000000000000000000000000")
      evaluator.evaluate("7 % 3").must_equal("1")
      evaluator.evaluate("-7 // 3").must_equal("-3")
      evaluator.evaluate("-7 % 3").must_equal("2")
    end

    it "names the tagged int class in plus/minus failures (live-verified vs 2.21.6)" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for +: '_AnsibleTaggedInt' and 'str'") do
        evaluator.evaluate("big + 'x'")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for -: '_AnsibleTaggedInt' and 'str'") do
        evaluator.evaluate("big - 'x'")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        %(can only concatenate str (not "_AnsibleTaggedInt") to str)) do
        evaluator.evaluate("'x' + big")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for +: '_AnsibleTaggedInt' and 'NoneType'") do
        evaluator.evaluate("big + none")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for *: '_AnsibleTaggedInt' and 'NoneType'") do
        evaluator.evaluate("big * none")
      end
    end

    it "words a wide repeat count as CPython's index overflow, either order" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        "cannot fit '_AnsibleTaggedInt' into an index-sized integer") do
        evaluator.evaluate("big * 'x'")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "cannot fit '_AnsibleTaggedInt' into an index-sized integer") do
        evaluator.evaluate("'x' * big")
      end
      assert_raises_message(Krikri::PlusMinusOperandError,
        "cannot fit '_AnsibleTaggedInt' into an index-sized integer") do
        evaluator.evaluate("[1] * big")
      end
    end

    it "words zero divisors like Python for bigint operands" do
      assert_raises_message(Krikri::PlusMinusOperandError, "division by zero") do
        evaluator.evaluate("big / 0")
      end
      assert_raises_message(Krikri::PlusMinusOperandError, "float division by zero") do
        evaluator.evaluate("big / 0.0")
      end
      assert_raises_message(Krikri::PlusMinusOperandError, "integer division or modulo by zero") do
        evaluator.evaluate("big // 0")
      end
      assert_raises_message(Krikri::PlusMinusOperandError, "integer modulo by zero") do
        evaluator.evaluate("big % 0")
      end
    end

    it "fails default() boolean validation, together, split and sort(attribute=) with real wording" do
      ex = assert_raises(Exception) { evaluator.evaluate("missing | default('x', big)") }
      ex.message.to_s.must_include("The 'boolean' argument must be of type 'bool', not 'int'")
      ex.message.to_s.includes?("BigIntValue").must_equal(false)
      ex = assert_raises(Exception) { evaluator.evaluate("lookup('together', big)") }
      ex.message.to_s.must_include("'_AnsibleTaggedInt' object is not iterable")
      ex = assert_raises(Exception) { evaluator.evaluate("'a,b' | split(big)") }
      ex.message.to_s.must_include("must be str or None, not _AnsibleTaggedInt")
      ex = assert_raises(Exception) { evaluator.evaluate("[1, 2] | sort(attribute=big)") }
      ex.message.to_s.must_include("object of type 'int' has no attribute 999999999999999999999999")
      evaluator.evaluate("[] | sort(attribute=big)").must_equal("[]")
      evaluator.evaluate("'x' * 3").must_equal("xxx")
    end
  end

  # Python's `+` keeps a tuple a tuple and refuses to mix it with any other
  # sequence class, and ansible inherits both (live-verified vs 2.21.6,
  # issue #2917). This evaluator's JSON store can only carry a tuple as the
  # array of its items, so the operand's own SOURCE shape is what decides.
  describe "tuple operands of `+`" do
    private def evaluator
      v = Hash(String, JSON::Any).new
      v["host"] = JSON::Any.new("web1")
      v["list1"] = JSON.parse(%([1, 2]))
      Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    end

    it "concatenates two tuple literals, also through extra grouping parens" do
      evaluator.evaluate("(1, 2) + (3, 4)").must_equal("[1,2,3,4]")
      evaluator.evaluate("((1, 2)) + ((3, 4))").must_equal("[1,2,3,4]")
    end

    it "keeps the tuple's own type through filters and structured evaluation" do
      value = evaluator.evaluate_structured("(1, 2) + (3, 4)")
      if value.nil?
        flunk("(1, 2) + (3, 4) evaluated to nothing")
      else
        value.to_json.must_equal("[1,2,3,4]")
      end
      evaluator.evaluate("((1, 2) + (3, 4)) | string").must_equal("(1, 2, 3, 4)")
      evaluator.evaluate("((1, 2) + (3, 4)) | default('x') | type_debug").must_equal("tuple")
    end

    it "concatenates single-element and empty tuple literals" do
      evaluator.evaluate("() + (1,)").must_equal("[1]")
    end

    it "raises Python's tuple/int TypeError for a tuple plus an int" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        %(can only concatenate tuple (not "int") to tuple)) do
        evaluator.evaluate("((1, 2) + (3))")
      end
    end

    it "raises Python's tuple/list TypeError for a tuple plus a list" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        %(can only concatenate tuple (not "list") to tuple)) do
        evaluator.evaluate("((1, 2)) + ['z']")
      end
    end

    it "raises Python's list/tuple TypeError for a list plus a tuple" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        %(can only concatenate list (not "tuple") to list)) do
        evaluator.evaluate("list1 + (3, 4)")
      end
    end

    it "raises Python's str/tuple TypeError for a string plus a tuple" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        %(can only concatenate str (not "tuple") to str)) do
        evaluator.evaluate("host + (3, 4)")
      end
    end

    it "still treats a parenthesized scalar as a scalar" do
      evaluator.evaluate("(host) + 'x'").must_equal("web1x")
    end
  end

  # Jinja2 binds `~` tighter than `+`/`-` (parser.parse_math1 -> parse_concat,
  # parser.py 3.1.6): `a ~ b + c` is `(a ~ b) + c`. The dispatch splits the
  # `+`/`-` first, so each operand may itself carry a top-level `~` - that
  # operand has to resolve as the concatenation, not raise a bogus
  # PlusMinusOperandError from the pre-the Jinja engine strict gate.
  describe "`~` binds tighter than `+`/`-`" do
    private def evaluator
      v = Hash(String, JSON::Any).new
      v["name"] = JSON::Any.new("foo")
      v["suffix"] = JSON::Any.new("bar")
      v["num"] = JSON::Any.new(2_i64)
      v["list1"] = JSON.parse(%(["a"]))
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    end

    it "concatenates `(a ~ b) + c` where both sides are strings" do
      evaluator.evaluate("name ~ '-' + '-' ~ suffix").must_equal("foo--bar")
    end

    it "resolves a `~` operand of `+` without raising the strict operand error" do
      evaluator.evaluate("name ~ '-' + '_' + suffix").must_equal("foo-_bar")
    end

    it "raises the str-plus-int TypeError for `(a ~ b) + int`, like Jinja2" do
      # Real jinja2: (name ~ num) is the str "foo2", + 2 is a TypeError.
      # The buggy `name ~ (num + 2)` parse would instead have produced
      # "foo4".
      assert_raises_message(Krikri::PlusMinusOperandError,
        %(can only concatenate str (not "int") to str)) do
        evaluator.evaluate("name ~ num + num")
      end
    end

    it "raises the int-plus-str TypeError for `int + (a ~ b)`, like Jinja2" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for +: 'int' and 'str'") do
        evaluator.evaluate("num + name ~ suffix")
      end
    end

    it "raises the str-minus-int TypeError for `(a ~ b) - int`, like Jinja2" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for -: 'str' and 'int'") do
        evaluator.evaluate("name ~ suffix - num")
      end
    end
  end

  # Jinja2/Python evaluate `a - b - c` left-associatively as `(a - b) - c`.
  # The engine-first attempt handles plain numerics; this pins the hand-rolled
  # fallback (exercised when the Jinja engine raises), whose split formerly cut at the
  # FIRST `-`, giving `a - (b - c)` and reporting the wrong operand class.
  describe "subtraction is left-associative in the fallback" do
    private def evaluator
      v = Hash(String, JSON::Any).new
      v["list1"] = JSON.parse(%([1, 2]))
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    end

    it "reports the leftmost `-` failure's operand class, not the tail's" do
      assert_raises_message(Krikri::PlusMinusOperandError,
        "unsupported operand type(s) for -: 'list' and 'int'") do
        evaluator.evaluate("list1 - 1 - 2")
      end
    end

    it "still subtracts two numeric operands" do
      v = Hash(String, JSON::Any).new
      v["a"] = JSON::Any.new(10_i64)
      v["b"] = JSON::Any.new(3_i64)
      v["c"] = JSON::Any.new(2_i64)
      Krikri::VariableSubstitutor::ExpressionEvaluator.new(v).evaluate("a - b - c").must_equal("5")
    end
  end

  describe "unknown lookups fail like Ansible (issues #511, #751)" do
    private def evaluator
      Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    end

    it "fails a lookup whose ns.coll collection is not installed, with Ansible's not-found message" do
      # Real ansible-core 2.21 (verified against geoffreyvanwyk.moodle's
      # own lookup('geoffreyvanwyk.moodle.php_version', ...), a lookup
      # plugin that does not exist anywhere): task-fatal
      # "The lookup plugin 'nope.nope.php_version' was not found." -
      # NOT the "undefined" sentinel the dispatch used to fall back to.
      # No loader [WARNING] precedes it any more: 2.21's loader swallows
      # the absent collection's ImportError (issue #965).
      ex = assert_raises(Krikri::PythonLookupRunner::LookupError) do
        evaluator.evaluate("lookup('nope.nope.php_version', moodle_version='4.5')")
      end
      ex.message.must_equal("The lookup plugin 'nope.nope.php_version' was not found.")
    end

    it "fails the same unknown lookup on the krikri-jinja engine path" do
      # The same lookup through a real {{ }} render rides the engine's
      # own dispatcher (python_lookup), which raises the same typed
      # LookupError.
      renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
      ex = assert_raises(Krikri::PythonLookupRunner::LookupError) do
        renderer.render("{{ lookup('nope.nope.jinja_lookup') }}")
      end
      ex.message.must_equal("The lookup plugin 'nope.nope.jinja_lookup' was not found.")
    end

    it "fails a bare lookup name that cannot be found, with Ansible's not-found message (issue #751)" do
      # Real ansible-core 2.21 (verified against the issue's own
      # query('nonexistent_lookup', 'a') repro): task-fatal
      # "The lookup plugin 'nonexistent_lookup' was not found." - the
      # "undefined" sentinel the dispatch used to fall back to let
      # query() collapse it to an empty list and a typo'd lookup name
      # silently emptied its consumer.
      ex = assert_raises(Krikri::PythonLookupRunner::LookupError) do
        evaluator.evaluate("lookup('nonexistent_lookup', moodle_version='4.5')")
      end
      ex.message.must_equal("The lookup plugin 'nonexistent_lookup' was not found.")
    end

    it "fails a lookup of a captured collection that is not installed (issue #3548)" do
      # krikri's baked tables know these names, but real fails to find a
      # plugin whose collection is absent, and so must krikri. A host that
      # has the collection answers with the plugin itself, so a name is only
      # checked where its file is missing; the last three exist nowhere.
      names = ["k8s", "consul_kv", "grafana_dashboard", "aws_ssm",
               "kubernetes.core.k8s", "kubernetes.core.not_there",
               "community.general.not_there", "community.okd.not_there"]
      missing = names.reject { |name| Krikri::PythonLookupRunner.find_source(name, nil, nil) }
      (missing.size >= 3).must_equal(true)
      missing.each do |name|
        ex = assert_raises(Krikri::PythonLookupRunner::LookupError) do
          evaluator.evaluate("lookup('#{name}', 'x')")
        end
        ex.message.must_equal("The lookup plugin '#{name}' was not found.")
      end
    end

    it "fails a tombstoned lookup with ansible's removal message (issue #3554)" do
      openshift = "The lookup plugin 'openshift' failed to load: The 'kubernetes.core.openshift' lookup plugin has been removed. " \
                  "The openshift lookup plugin was slated for deprecation in Ansible 2.10 and has been removed. " \
                  "Use kubernetes.core.k8s instead. This feature was removed from collection 'kubernetes.core' version 0.1.0."
      ex = assert_raises(Krikri::PythonLookupRunner::LookupUnavailableError) do
        evaluator.evaluate("lookup('openshift', 'x')")
      end
      ex.message.must_equal(openshift)
      ex.kind.must_equal("load")
      ex.chained?.must_equal(false)

      manifold = "The lookup plugin 'community.general.manifold' failed to load: The 'community.general.manifold' lookup plugin has been removed. " \
                 "Company was acquired in 2021 and service was ceased afterwards. " \
                 "This feature was removed from collection 'community.general' version 11.0.0."
      ex2 = assert_raises(Krikri::PythonLookupRunner::LookupUnavailableError) do
        evaluator.evaluate("lookup('community.general.manifold', 'x')")
      end
      ex2.message.must_equal(manifold)
    end

    it "fails a tombstoned lookup on the krikri-jinja engine path (issue #3554)" do
      renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
      ex = assert_raises(Krikri::PythonLookupRunner::LookupUnavailableError) do
        renderer.render("{{ lookup('openshift', 'x') }}")
      end
      ex.message.must_equal("The lookup plugin 'openshift' failed to load: The 'kubernetes.core.openshift' lookup plugin has been removed. " \
                            "The openshift lookup plugin was slated for deprecation in Ansible 2.10 and has been removed. " \
                            "Use kubernetes.core.k8s instead. This feature was removed from collection 'kubernetes.core' version 0.1.0.")
    end

    it "fails an ansible.builtin-prefixed unknown lookup with the name as spelled (issue #751)" do
      # Real (live-verified vs 2.19.11) words the same failure for the
      # fully-qualified spelling with the FQCN the task wrote, not the
      # stripped bare form the dispatch normalized to.
      ex = assert_raises(Krikri::PythonLookupRunner::LookupError) do
        evaluator.evaluate("lookup('ansible.builtin.nonexistent_lookup', moodle_version='4.5')")
      end
      ex.message.must_equal("The lookup plugin 'ansible.builtin.nonexistent_lookup' was not found.")
    end

    it "executes a bare name an installed collection provides (issue #3554)" do
      # Bare lookup names are scanned across EVERY installed collection
      # (live-verified vs 2.19.11: bare `dig` runs community.general's
      # plugin with no `collections:` keyword anywhere). That used to
      # degrade to the pre-#751 "undefined" placeholder since krikri had
      # no implementation; installed collection lookup plugins now EXECUTE
      # (#3548/#3554), so the bare name resolves to the plugin's own
      # answer - byte-identical to real ansible (127.0.0.1 for localhost).
      evaluator.evaluate("lookup('dig', 'localhost')").must_equal("127.0.0.1")
    end

    it "still resolves a known fully-qualified builtin lookup" do
      # ansible.builtin is stripped before the not-found gate, so
      # `lookup('ansible.builtin.env', ...)` must keep working - the
      # never-fail carve-outs must not swallow the legitimate spellings
      # alongside the unknown ones.
      evaluator.evaluate("lookup('ansible.builtin.env', 'PATH')").wont_equal("undefined")
    end
  end

  # issue #1511: `{{ lookup('kpg_undefined') }}` used to render the literal
  # "undefined" and the task ran green, where real ansible fails it at arg
  # finalization with "The lookup plugin 'kpg_undefined' was not found.".
  # The bare-name gate answers from krikri's OWN baked lookup tables (the
  # pinned ansible-core name set plus the captured collections' lookup
  # plugins), so it gives real's definite refusal on every controller -
  # including one with no ansible-core and no collections installed at all
  # - and the answer never varies with the environment.
  describe "unknown bare lookup (issue #1511)" do
    serial!

    private def evaluator
      Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    end

    it "fails it with Ansible's not-found message instead of rendering the 'undefined' sentinel" do
      ex = assert_raises(Krikri::PythonLookupRunner::LookupError) do
        evaluator.evaluate("lookup('kpg_undefined')")
      end
      ex.message.must_equal("The lookup plugin 'kpg_undefined' was not found.")
    end

    it "keeps a native builtin lookup working (the baked name set must not refuse them)" do
      evaluator.evaluate("lookup('env', 'PATH')").wont_equal("undefined")
    end

    it "answers the same with ANSIBLE_COLLECTIONS_PATH pointing at an unrelated tree" do
      # The lookup decision is baked, not scanned: re-pointing the
      # collection env at a scratch tree (which no longer even exists)
      # must not change a single answer.
      begin
        ENV["ANSIBLE_COLLECTIONS_PATH"] = "/nonexistent/krikri-lookup-fixture"
        Krikri::CollectionIndex.reset!
        ex = assert_raises(Krikri::PythonLookupRunner::LookupError) do
          evaluator.evaluate("lookup('kpg_undefined')")
        end
        ex.message.must_equal("The lookup plugin 'kpg_undefined' was not found.")
        evaluator.evaluate("lookup('env', 'PATH')").wont_equal("undefined")
      ensure
        ENV.delete("ANSIBLE_COLLECTIONS_PATH")
        Krikri::CollectionIndex.reset!
      end
    end
  end

  describe "lookup() with non-string results keeps the list (issue #695)" do
    private def ansible_importable : Bool
      python = Krikri::PythonLookupRunner.python_executable
      return false unless python
      status = Process.run(python, ["-c", "from ansible.plugins.lookup import LookupBase"],
        output: Process::Redirect::Close, error: Process::Redirect::Close)
      status.success?
    end

    private def plugin_dir_evaluator(dir : String)
      Krikri::VariableSubstitutor::ExpressionEvaluator.new({
        "role_path"    => JSON::Any.new(dir),
        "playbook_dir" => JSON::Any.new(dir),
      })
    end

    private def plugin_dir_renderer(dir : String)
      Krikri::VariableSubstitutor::JinjaRenderer.new({
        "role_path"    => JSON::Any.new(dir),
        "playbook_dir" => JSON::Any.new(dir),
      })
    end

    private def write_lookup_plugin(dir : String, name : String, content : String) : Nil
      Dir.mkdir_p(File.join(dir, "lookup_plugins"))
      File.write(File.join(dir, "lookup_plugins", name), content)
    end

    # ansible-core's _invoke_lookup joins a wantlist=False result with
    # ",".join and returns the sequence AS-IS when that raises TypeError -
    # so one non-string element keeps the real list, and a
    # BIGINT_SENTINEL_PREFIX-marked string (a wide int a plugin returned)
    # is such an element: joining it used to leak the marker into the
    # rendered text. Verified live vs ansible-playbook 2.19.11:
    # lookup() of a plugin returning [2**150, 6] prints the LIST.
    it "keeps a wide-int result a list on the hand-rolled path" do
      return unless ansible_importable
      dir = File.join(Dir.tempdir, "krikri-lookup-join-#{Random.rand(1_000_000)}")
      Dir.mkdir_p(dir)
      wide = (BigInt.new(2) ** 150).to_s
      write_lookup_plugin(dir, "bigintl.py", <<-PYTHON)
        from ansible.plugins.lookup import LookupBase

        class LookupModule(LookupBase):
            def run(self, terms, variables=None, **kwargs):
                return [2 ** 150, 6]
        PYTHON
      begin
        result = plugin_dir_evaluator(dir).evaluate("lookup('bigintl', 3)")
        parsed = Krikri::BigJson.parse(result)
        Krikri.bigint_digits(parsed.as_a[0]).must_equal(wide)
        parsed.as_a[1].as_i?.must_equal(6)
      ensure
        FileUtils.rm_r(dir)
      end
    end

    it "keeps a small-int result a list on the hand-rolled path" do
      return unless ansible_importable
      dir = File.join(Dir.tempdir, "krikri-lookup-join-#{Random.rand(1_000_000)}")
      Dir.mkdir_p(dir)
      write_lookup_plugin(dir, "smalll.py", <<-PYTHON)
        from ansible.plugins.lookup import LookupBase

        class LookupModule(LookupBase):
            def run(self, terms, variables=None, **kwargs):
                return [5, 6]
        PYTHON
      begin
        # The kept list renders as Python repr (ansible's "X [5, 6] Y"
        # inside mixed text), not the internal JSON-compact form.
        plugin_dir_evaluator(dir).evaluate("lookup('smalll', 3)").must_equal("[5, 6]")
      ensure
        FileUtils.rm_r(dir)
      end
    end

    it "still comma-joins an all-string result on the hand-rolled path" do
      return unless ansible_importable
      dir = File.join(Dir.tempdir, "krikri-lookup-join-#{Random.rand(1_000_000)}")
      Dir.mkdir_p(dir)
      write_lookup_plugin(dir, "strl.py", <<-PYTHON)
        from ansible.plugins.lookup import LookupBase

        class LookupModule(LookupBase):
            def run(self, terms, variables=None, **kwargs):
                return ["bob", "alice"]
        PYTHON
      begin
        plugin_dir_evaluator(dir).evaluate("lookup('strl', 3)").must_equal("bob,alice")
      ensure
        FileUtils.rm_r(dir)
      end
    end

    it "unwraps a one-element non-string custom lookup result like ansible (issue #698, #3199)" do
      return unless ansible_importable
      dir = File.join(Dir.tempdir, "krikri-lookup-join-#{Random.rand(1_000_000)}")
      Dir.mkdir_p(dir)
      write_lookup_plugin(dir, "singlel.py", <<-PYTHON)
        from ansible.plugins.lookup import LookupBase

        class LookupModule(LookupBase):
            def run(self, terms, variables=None, **kwargs):
                return [42]
        PYTHON
      begin
        evaluator = plugin_dir_evaluator(dir)
        evaluator.evaluate("lookup('singlel', 3)").must_equal("42")
        evaluator.evaluate("42 != lookup('singlel', 3)").must_equal("False")
        JSON.parse(evaluator.evaluate("query('singlel', 3)")).as_a.map(&.as_i).must_equal([42])
        JSON.parse(evaluator.evaluate("lookup('singlel', 3, wantlist=True)")).as_a.map(&.as_i).must_equal([42])
      ensure
        FileUtils.rm_r(dir)
      end
    end

    it "keeps a wide-int result a list on the jinja engine path" do
      return unless ansible_importable
      dir = File.join(Dir.tempdir, "krikri-lookup-join-#{Random.rand(1_000_000)}")
      Dir.mkdir_p(dir)
      wide = (BigInt.new(2) ** 150).to_s
      write_lookup_plugin(dir, "bigintl.py", <<-PYTHON)
        from ansible.plugins.lookup import LookupBase

        class LookupModule(LookupBase):
            def run(self, terms, variables=None, **kwargs):
                return [2 ** 150, 6]
        PYTHON
      begin
        rendered = plugin_dir_renderer(dir).render("{{ lookup('bigintl', 3) }}")
        parsed = Krikri::BigJson.parse(rendered)
        Krikri.bigint_digits(parsed.as_a[0]).must_equal(wide)
        parsed.as_a[1].as_i?.must_equal(6)
      ensure
        FileUtils.rm_r(dir)
      end
    end

    # The EMBEDDED form (mixed text around the span): a list-kept result
    # renders the way a list renders inside a string in ansible - Python
    # repr - never the internal JSON-compact form ("X [1,2] Y" was the
    # round-2 divergence, live-verified: ansible prints "X [1, 2] Y").
    # Verified against ansible-playbook 2.19.11.
    it "renders an embedded list-kept lookup result as Python repr" do
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
      evaluator.evaluate("lookup('flattened', [1, 2])").must_equal("[1, 2]")
      substitute = Krikri::VarSubstitutor.new(vars: Hash(String, JSON::Any).new, host_name: "localhost")
      substitute.substitute(%(X {{ lookup('flattened', [1, 2]) }} Y), output: true).must_equal("X [1, 2] Y")
    end

    # The provenance rule: a lookup('file') whose CONTENT merely looks
    # like a JSON array is a joined/str result - its text stays verbatim,
    # never re-rendered as repr (ansible prints the file's exact bytes).
    it "keeps a file lookup's JSON-looking content verbatim in embedded text" do
      dir = Dir.tempdir
      path = File.join(dir, "krikri-file-lookup-json-#{Random.rand(1_000_000)}.txt")
      File.write(path, "[1,2]")
      begin
        evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
        evaluator.evaluate("lookup('file', #{path.inspect})").must_equal("[1,2]")
      ensure
        File.delete(path) if File.exists?(path)
      end
    end
  end

  # Characterization corpus for the unified top-level depth/quote scanner
  # (#3461): every former scanner copy pins its observable rules through
  # the public evaluate surface before the dedup, so semantic drift in
  # the unification shows up here.
  describe "top-level scanner characterization (issue #3461)" do
    it "scanner: nested quotes neither split nor close early for +" do
      v = Hash(String, JSON::Any).new
      v["b"] = JSON::Any.new("B")
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
      evaluator.evaluate(%("x'y" + b)).must_equal("x'yB")
    end

    it "scanner: brackets nest depth for * splitting" do
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
      evaluator.evaluate("[1 * 2] | length").must_equal("1")
    end

    it "scanner: bracket keywords report at depth 0 for indexed access" do
      v = Hash(String, JSON::Any).new
      v["items"] = JSON.parse(%(["a", "b"]))
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
      evaluator.evaluate("items[1]").must_equal("b")
      evaluator.evaluate("(items)[0]").must_equal("a")
    end

    it "scanner: comparison detection ignores operators in quotes and parens" do
      v = Hash(String, JSON::Any).new
      v["a"] = JSON::Any.new(1_i64)
      v["b"] = JSON::Any.new(2_i64)
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
      evaluator.evaluate("a + (b if (b > 0) else 0)").must_equal("3")
      evaluator.evaluate("'x > y'").must_equal("x > y")
    end

    it "scanner: trailing comma is dropped in list and dict literals" do
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
      evaluator.evaluate("[1, 2, ] | length").must_equal("2")
      evaluator.evaluate("{'a': 1, }['a']").must_equal("1")
    end

    it "scanner: minus splits at the last top-level dash, float exponent excluded" do
      v = Hash(String, JSON::Any).new
      v["a"] = JSON::Any.new(10_i64)
      v["b"] = JSON::Any.new(3_i64)
      v["c"] = JSON::Any.new(2_i64)
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
      evaluator.evaluate("a - b - c").must_equal("5")
      evaluator.evaluate("a - 1e-5").must_equal("9.99999")
    end

    it "scanner: tilde splits only at top level" do
      v = Hash(String, JSON::Any).new
      v["a"] = JSON::Any.new("A")
      v["b"] = JSON::Any.new("B")
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
      evaluator.evaluate("'x~y' ~ a ~ ('~' ~ b)").must_equal("x~yA~B")
    end

    it "scanner: double slash lexes as one operator" do
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
      evaluator.evaluate("10 // 3").must_equal("3")
      evaluator.evaluate("10 % 3").must_equal("1")
    end

    it "scanner: pipe inside quotes is not a filter split" do
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
      evaluator.evaluate("'a|b' | upper").must_equal("A|B")
    end
  end

  # issue #3679/#3957: the strict-undefined probe re-renders the expression, so
  # calling it after an engine failure ran a side-effecting lookup again. A
  # side-effecting expression whose engine render fails must surface that
  # failure directly instead of falling back to a second evaluation.
  describe "side-effecting lookups in comparison and mult/div fallbacks" do
    it "does not probe a comparison expression that already ran lookup('pipe', ...)" do
      counter = PluginSpecHelper.tmp_path("probe-comparison-side-effect")
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
      assert_raises_message(Krikri::PlusMinusOperandError,
        "can only concatenate str (not \"list\") to str") do
        evaluator.evaluate("lookup('pipe', 'echo x >> #{counter}') + [] == 1")
      end
      File.read_lines(counter).size.must_equal(1)
    end

    it "evaluates a side-effecting comparison operand only once" do
      counter = PluginSpecHelper.tmp_path("comparison-side-effect-once")
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
      assert_raises_message(Krikri::VariableSubstitutor::ComparisonTypeError,
        "'<' not supported between instances of 'str' and 'int'") do
        evaluator.evaluate("(lookup('pipe', 'echo x >> #{counter}; echo 7') | trim) < 10")
      end
      File.read_lines(counter).size.must_equal(1)
    end

    it "does not probe a mult/div expression that already ran lookup('pipe', ...)" do
      counter = PluginSpecHelper.tmp_path("probe-mult-div-side-effect")
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
      assert_raises_message(Krikri::UndefinedVariableError, /'missing_var' is undefined/) do
        evaluator.evaluate("lookup('pipe', 'echo x >> #{counter}') * missing_var")
      end
      File.read_lines(counter).size.must_equal(1)
    end
  end

  # issue #3704: the expression evaluator's private side_effecting_call? was a
  # weaker duplicate of the shared guard. It missed spaced lookup/q calls and
  # custom filter plugins (double-running side effects) while matching literal
  # text like 'lookup(' (skipping structured container formatting).
  describe "shared side-effect guard" do
    it "recognizes spaced lookup and q calls but not quoted or prefixed substrings" do
      Krikri.probe_has_side_effecting_call?("lookup ('url', 'http://x')").must_equal(true)
      Krikri.probe_has_side_effecting_call?("q('file', '/tmp/x')").must_equal(true)
      Krikri.probe_has_side_effecting_call?("mylookup('x')").must_equal(false)
      Krikri.probe_has_side_effecting_call?("['lookup(']").must_equal(false)
    end

    it "formats a container containing literal lookup( text as Python repr" do
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
      evaluator.evaluate_output("['lookup(']").must_equal("['lookup(']")
    end

    it "does not render a custom filter twice when formatting container-shaped output" do
      dir = PluginSpecHelper.tmp_path("expression-filter-guard")
      Dir.mkdir_p(File.join(dir, "filter_plugins"))
      File.write(File.join(dir, "filter_plugins", "bump.py"), <<-PY)
        import os


        def bump(value, path):
            p = os.path.join(path, "count.txt")
            with open(p, "a") as f:
                f.write("x")
            return "[1]"


        class FilterModule(object):
            def filters(self):
                return {"bump": bump}
        PY
      v = Hash(String, JSON::Any).new
      v["playbook_dir"] = JSON::Any.new(dir)
      v["count_dir"] = JSON::Any.new(dir)
      evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
      evaluator.evaluate_output("'' | bump(count_dir)").must_equal("[1]")
      File.read(File.join(dir, "count.txt")).size.must_equal(1)
    end

    it "recognizes a custom filter named in a map/select string argument" do
      dir = PluginSpecHelper.tmp_path("expression-filter-call-arg-guard")
      Dir.mkdir_p(File.join(dir, "filter_plugins"))
      File.write(File.join(dir, "filter_plugins", "bump.py"), <<-PY)
        class FilterModule(object):
            def filters(self):
                return {"bump": lambda value: value}
        PY
      v = Hash(String, JSON::Any).new
      v["role_path"] = JSON::Any.new(dir)
      v["playbook_dir"] = JSON::Any.new(dir)
      Krikri.probe_has_plugin_filter_call?("['a'] | map('bump', count_dir)", v).must_equal(true)
      Krikri.probe_has_plugin_filter_call?("['a'] | select('bump')", v).must_equal(true)
      Krikri.probe_has_plugin_filter_call?("['a'] | reject('bump')", v).must_equal(true)
      Krikri.probe_has_plugin_filter_call?("['a'] | selectattr('bump')", v).must_equal(true)
      Krikri.probe_has_plugin_filter_call?("\"map('bump')\" == x", v).must_equal(false)
    end
  end
end
