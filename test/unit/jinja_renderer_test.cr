require "../minitest_helper"
require "http/server"
require "../../src/krikri/variable_substitutor/jinja_renderer"
require "../../src/krikri/variable_substitutor/expression_evaluator"
# The custom Crinja filters/tests (`comment`, `ternary`, `ansible.builtin.*`
# aliases, ...) are registered by jinja_filters.cr's own require-time
# `Crinja.filter`/`Crinja.test` calls - without it this spec compiles against
# a bare Crinja environment and every filter-backed render falls back to the
# raw template text.
require "../../src/krikri/krikri_jinja_filters"

# Same tiny local HTTP server pattern as url_lookup_spec.cr, reused here
# to test lookup('url', ...) reaching Crinja's own global function (real
# .j2 template files), not just ExpressionEvaluator's plain `{{ }}` path.
CRINJA_URL_LOOKUP_BODY = "line one\nline two\nline three\n"

CRINJA_URL_LOOKUP_TEST_SERVER = HTTP::Server.new do |context|
  case context.request.path
  when "/lines.txt"
    context.response.status_code = 200
    context.response.print(CRINJA_URL_LOOKUP_BODY)
  when "/redirect.txt"
    context.response.status_code = 302
    context.response.headers["Location"] = "/lines.txt"
  else
    context.response.status_code = 404
  end
end
CRINJA_URL_LOOKUP_TEST_ADDRESS = CRINJA_URL_LOOKUP_TEST_SERVER.bind_unused_port
spawn { CRINJA_URL_LOOKUP_TEST_SERVER.listen }
Fiber.yield

CRINJA_URL_LOOKUP_BASE = "http://#{CRINJA_URL_LOOKUP_TEST_ADDRESS}"

describe Krikri::VariableSubstitutor::JinjaRenderer do
  serial! # mutates process-global state (ENV / engine settings)

  it "re-templates a variable whose own value is itself a {{ }} expression" do
    # Real bug found benchmarking geerlingguy.nginx: role defaults/main.yml
    # commonly defines a var whose *value* is itself more Jinja -
    # `nginx_worker_processes: '"{{ ansible_processor_vcpus | default(
    # ansible_processor_count) }}"'` - relying on Ansible's own
    # recursive re-templating of every variable value wherever it's used,
    # including inside a real .j2 template FILE (not just a plain task
    # param `{{ }}`, which VarSubstitutor#substitute already handles via
    # its own multi-pass loop). Jinja2 itself has no such recursive
    # behavior - a variable's string value is just a string to it - so
    # `{{ nginx_worker_processes }}` in nginx.conf.j2 rendered the
    # literal, still-unparsed inner `{{ ... }}` text straight into the
    # config file, which nginx's own parser then rejected outright
    # ("worker_processes directive invalid value").
    v = Hash(String, JSON::Any).new
    v["ansible_processor_count"] = JSON::Any.new(1_i64)
    v["nginx_worker_processes"] = JSON::Any.new(%("{{ ansible_processor_vcpus | default(ansible_processor_count) }}"))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("worker_processes  {{ nginx_worker_processes }};").must_equal(%(worker_processes  "1";))
  end

  it "renders only the selected dict member on a subscript, leaving its sibling's lookup unrun (issue #3007)" do
    side = PluginSpecHelper.tmp_path("issue3007_unselected_member_side_effect")
    v = Hash(String, JSON::Any).new
    v["sys_key"] = JSON::Any.new("sys")
    v["p_by_persona"] = JSON.parse(%({"sys": "/x", "usr": "{{ lookup('pipe', 'touch #{side}') }}"}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ p_by_persona[sys_key] }}").must_equal("/x")
    File.exists?(side).must_equal(false)
  end

  it "renders a later subscript or whole read of a partially rendered dict without leaving raw template text (issue #3007)" do
    v = Hash(String, JSON::Any).new
    v["sys_key"] = JSON::Any.new("sys")
    v["home"] = JSON::Any.new("/home/me")
    v["p_by_persona"] = JSON.parse(%({"sys": "/x", "usr": "{{ home }}/u"}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ p_by_persona[sys_key] }}|{{ p_by_persona['usr'] }}").must_equal("/x|/home/me/u")
    whole = renderer.render("{{ p_by_persona[sys_key] }}|{{ p_by_persona }}")
    whole.includes?("/home/me/u").must_equal(true)
    whole.includes?("{{").must_equal(false)
  end

  it "renders a dict member chosen by get when another read narrows the same dict, leaving siblings unrun (issue #3156)" do
    side = PluginSpecHelper.tmp_path("issue3156_get_sibling_side_effect")
    v = Hash(String, JSON::Any).new
    v["major"] = JSON::Any.new("42")
    v["fallback"] = JSON::Any.new("43")
    v["speed"] = JSON::Any.new("0")
    v["settings"] = JSON.parse(
      %({"dconf_default": {"interface": "true"}, "42": {"speed": "{{ speed }}"}, "43": {"privacy": "30"}, "sibling": "{{ lookup('pipe', 'touch #{side}') }}"}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    rendered = renderer.render(
      "{% set merged = settings.dconf_default | combine(settings.get(major, settings[fallback])) %}{{ merged.speed }}")
    rendered.must_equal("0")
    rendered.includes?("{{").must_equal(false)
    File.exists?(side).must_equal(false)
  end

  it "renders the member chosen by a dynamic subscript key under a default filter (issue #3168)" do
    v = Hash(String, JSON::Any).new
    v["version"] = JSON::Any.new("7.2")
    v["ansible_facts"] = JSON.parse(%({"os_family": "Debian"}))
    v["_virtualbox_package"] = JSON.parse(
      %({"default": "VirtualBox-{{ version }}", "Debian": "virtualbox-{{ version }}"}))
    v["virtualbox_package"] = JSON::Any.new(
      "{{ _virtualbox_package[ansible_facts['os_family']] | default(_virtualbox_package['default']) }}")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    reads = Krikri::VariableSubstitutor::ExpressionReadPaths.new(
      "_virtualbox_package[ansible_facts['os_family']] | default(_virtualbox_package['default'])", v).read_accesses
    reads["_virtualbox_package"]?.must_be_nil
    renderer.render("{{ virtualbox_package }}").must_equal("virtualbox-7.2")
  end

  it "repeats a string by an Int64 count, not just Int32 (the '| int' filter's own output type)" do
    # Real bug found benchmarking jtyr.motd's own MOTD-formatting
    # template: `{{ ' ' * (motd_initial_spaces | int) }}`. Crinja's `*`
    # operator's string-repeat branch only recognized Float64 | Int32
    # for the numeric operand - the `| int` filter produces an Int64,
    # so this fell through to the generic "Both operators need to be
    # numeric" error even though the operand genuinely was a real
    # integer, just the wrong Crystal integer width. Fixed upstream in
    # the vendored crinja fork (crystal-play-0.9.20).
    v = Hash(String, JSON::Any).new
    v["n"] = JSON::Any.new("3")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ '-' * (n | int) }})).must_equal("---")
  end

  it "re-templates a variable whose own value references inventory_hostname against the REAL host, not the literal string \"localhost\"" do
    # Real bug found benchmarking robertdebock.common: its own
    # `common_hostname: "{{ inventory_hostname }}"` default needs
    # re-templating (its raw value is itself unrendered {{ }} text,
    # same class as the spec above) via prepare_crinja_vars's own
    # internal VarSubstitutor.new(vars: @vars) - which omitted
    # host_name:, silently defaulting to the *literal* string
    # "localhost" (VarSubstitutor's own former default) and clobbering
    # vars["inventory_hostname"] (already correctly set to the real
    # host by TaskExecutor#build_vars_context) for the lifetime of that
    # re-render pass. Every host in the play got "localhost" baked into
    # common_hostname regardless of its real inventory name - silently
    # renaming every managed host to "localhost" via ansible.builtin.
    # hostname.
    v = Hash(String, JSON::Any).new
    v["inventory_hostname"] = JSON::Any.new("web1.example.com")
    v["common_hostname"] = JSON::Any.new("{{ inventory_hostname }}")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("hostname is {{ common_hostname }}").must_equal("hostname is web1.example.com")
  end

  it "wordwrap packs whole words onto each line (real Python textwrap.wrap semantics), not fixed-width character chunks" do
    # Real bug found benchmarking robertdebock.functions (round 116):
    # the vendored Crinja fork's wordwrap filter chopped the source
    # line into fixed-width character chunks unconditionally, giving a
    # completely different output shape than Ansible's own
    # wordwrap (which calls Python's textwrap.wrap - greedy whole-word
    # packing, only breaking within a word when it alone exceeds
    # width). Fixed upstream in the Crinja fork (crystal-play-0.9.11).
    v = Hash(String, JSON::Any).new
    v["s"] = JSON::Any.new("Extra spaces.")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ s | wordwrap(5) }}").must_equal("Extra\nspace\ns.")
  end

  it "wordwrap keeps the space before a split long word and drops trailing whitespace at the end of the text, like textwrap" do
    # Real divergence from ansible-playbook (issue #137, robertdebock.functions):
    # textwrap keeps the space that ends a line before a split long word
    # ("with \ninteg") but drops whitespace at the very end of the text.
    v = Hash(String, JSON::Any).new
    v["s"] = JSON::Any.new("A line with integers. 1, 2 & 3.")
    t = Hash(String, JSON::Any).new
    t["s"] = JSON::Any.new("Extra spaces. ")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render("{{ s | wordwrap(5) }}").must_equal("A\nline\nwith \ninteg\ners.\n1, 2\n& 3.")
    Krikri::VariableSubstitutor::JinjaRenderer.new(t).render("{{ s | wordwrap(5) }}").must_equal("Extra\nspace\ns.")
  end

  it "unpacks a starred sequence into a filter's arguments (issue #1453)" do
    # kpg-playbook-generator's "Kpg star args" probes put
    # `{{ 'x' | kpg_multi(*['a', 'b']) }}` in a play var and in a module
    # arg; Jinja2 treats a filter call like any other call, so the
    # sequence's elements arrive as separate positional arguments and
    # ansible renders x|a|b. The engine unpacked `*` only for bare
    # function calls, so the filter got ONE list argument and rendered
    # x|['a', 'b'] - listed here with builtin filters so the spec does
    # not depend on a filter_plugins/*.py being importable.
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(Hash(String, JSON::Any).new)

    renderer.render("{{ 'abc' | replace(*['a', 'x']) }}").must_equal("xbc")
    renderer.render("{{ ['a', 'b'] | join(*['-']) }}").must_equal("a-b")
    # `*[]` contributes no argument at all (join's separator stays "").
    renderer.render("{{ ['a', 'b'] | join(*[]) }}").must_equal("ab")
    # `**mapping` is the keyword-argument half of the same unpacking.
    renderer.render("{{ 'a-b' | replace(**{'old': 'a', 'new': 'x'}) }}").must_equal("x-b")
  end

  it "re-renders a nested-template variable back to its real array type, not the array's stringified text" do
    # Real bug found benchmarking robertdebock.docker (round 104):
    # `docker_pip_packages: "{{ _docker_pip_packages[ansible_facts[
    # 'os_family']] | default(_docker_pip_packages['default']) }}"`
    # (robertdebock.docker's own vars/main.yml) - a var whose ENTIRE
    # value (nothing else around it) is a `{{ }}` expression that
    # itself evaluates to a real list. #prepare_crinja_vars always
    # wrapped the re-rendered result as a plain String (the STRING
    # "[\"docker\"]", 10 characters), never re-parsing it back to JSON
    # - so `docker_pip_packages | length` measured the STRING's
    # character count (10) instead of the list's element count (1),
    # and the role's own `when: docker_pip_packages | length > 0`
    # guard on its "Install docker pip packages" task always passed
    # even for the empty-list Debian case, feeding `ansible.builtin.
    # pip: name: "[]"` the literal string "[]" as a package name
    # ("ERROR: Invalid requirement: '[]'"). Distinguished from the
    # nginx_worker_processes case above (which must NOT be reparsed,
    # since its literal surrounding quote characters are meaningful
    # output) by requiring the raw value to be a PURE `{{ }}` span
    # with nothing else around it.
    v = Hash(String, JSON::Any).new
    v["inner_list"] = JSON::Any.new("{{ ['docker'] }}")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ inner_list | length }}").must_equal("1")
  end

  it "re-templates a still-unrendered {{ }} nested inside a list-of-dicts variable's own field" do
    # Real bug found benchmarking geerlingguy.postgresql: its own
    # pg_hba.conf.j2 iterates `postgresql_hba_entries` (a list of
    # dicts) via `{% for client in ... %} ... {{ client.auth_method
    # }} ...{% endfor %}`, where each entry's `auth_method:` field is
    # itself `"{{ postgresql_auth_method }}"` - a role default computed
    # from ANOTHER default. #prepare_crinja_vars only ever re-rendered
    # a *top-level* String value - `postgresql_hba_entries` itself is
    # an Array, so it never even reached the `raw.is_a?(String)` check
    # at all, and the literal unrendered "{{ postgresql_auth_method }}"
    # text landed straight into the rendered config file (PostgreSQL
    # then refused to start: "invalid authentication method '{{'").
    v = Hash(String, JSON::Any).new
    v["postgresql_auth_method"] = JSON::Any.new("md5")
    v["postgresql_hba_entries"] = JSON.parse(%([{"type": "host", "auth_method": "{{ postgresql_auth_method }}"}]))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    result = renderer.render("{% for client in postgresql_hba_entries %}{{ client.type }} {{ client.auth_method }}{% endfor %}")
    result.must_equal("host md5")
  end

  it "leaves an ordinary variable (no embedded template) unaffected" do
    v = Hash(String, JSON::Any).new
    v["greeting"] = JSON::Any.new("hello")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ greeting }}, world").must_equal("hello, world")
  end

  it "supports Python's str.split(...) method-call syntax inside a {% if %}" do
    # Real bug found benchmarking geerlingguy.solr: its own
    # solr_default_core_path default is `{% if solr_version.split('.')
    # [0] < '9' %}...{% endif %}` - a plain Crystal String doesn't
    # implement crinja_call, so `.split(...)` resolved as "split is
    # undefined" (Crinja::TypeError), and JinjaRenderer#render's own
    # blanket `rescue` then returned the ENTIRE template - not just the
    # one broken expression - completely unrendered. The plain
    # hand-rolled {{ }} evaluator already supported `.split(...)`
    # standalone (`{{ solr_version.split('.')[0] }}`) - this gap was
    # Crinja-only, and only surfaced once `.split` sat inside a `{%
    # if %}` (which forces escalation to the full Crinja renderer).
    v = Hash(String, JSON::Any).new
    v["solr_version"] = JSON::Any.new("8.11.2")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{% if solr_version.split('.')[0] < '9' %}old{% else %}new{% endif %}").must_equal("old")
  end

  it "does not eat a literal space right after a block tag under trim_blocks (only a real newline)" do
    # Real bug found benchmarking geerlingguy.solr: solr_default_core_
    # path's own default is `{% if ... %}{{ a }}/conf/{% else %}{{ a
    # }}/conf/{% endif %}`, used inside `command: "cp -r {{
    # solr_default_core_path }} {{ solr_home }}/data/{{ item }}/"` -
    # the space between the two cp arguments sits right after `{%
    # endif %}` with no newline before the next `{{ }}`. Jinja2's
    # trim_blocks only ever removes a newline immediately following a
    # block tag - it should do nothing when there's no newline there.
    # Crinja's own StringTrimmer.trim, when the text segment right
    # after a block tag has no newline in it at all, unconditionally
    # lstripped the WHOLE segment (correct only for an explicit `{%-
    # %}` minus-trim, not for trim_blocks alone), eating the space and
    # gluing both cp arguments into one ("cp: missing destination file
    # operand").
    v = Hash(String, JSON::Any).new
    v["x"] = JSON::Any.new(true)
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("cp -r {% if x %}A{% else %}B{% endif %} /dest/").must_equal("cp -r A /dest/")
  end

  it "defaults the comment filter to a bare '#' style" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ 'Ansible managed' | comment }}").must_equal("#\n# Ansible managed\n#")
  end

  it "exposes the whole variable scope under the 'vars' magic variable, for dynamic-key lookups" do
    # Real bug found benchmarking openstack.ansible-hardening's own
    # audit-rule template: `{% if vars['security_rhel7_audit_' +
    # command_sanitized] | bool %}` (picking which of ~40 individually-
    # named enable/disable flags applies to the audit rule currently
    # being rendered) - Ansible's own `vars` magic variable, a dict
    # of the whole current scope, entirely absent before ("vars is
    # undefined" failed the whole template render outright).
    v = Hash(String, JSON::Any).new
    v["security_rhel7_audit_foo"] = JSON::Any.new(true)
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ vars['security_rhel7_audit_foo'] }}").must_equal("True")
  end

  it "honors decoration= for a non-'#' comment style" do
    # Real bug found benchmarking geerlingguy.php: `{{ ansible_managed |
    # comment(decoration='; ') }}` (www.conf.j2's own header, a php-fpm
    # INI-style pool file) previously ignored decoration= entirely and
    # always used "#" - not a valid INI comment character, so php-fpm's
    # own config parser rejected the file outright at startup ("value is
    # NULL for a ZEND_INI_PARSER_ENTRY"), even though the file looked
    # fine to a human reader.
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ 'Ansible managed' | comment(decoration='; ') }}").must_equal(";\n; Ansible managed\n;")
  end

  it "resolves a fully-qualified collection filter name (ansible.builtin.X) to the same bare filter" do
    # Real bug found benchmarking robertdebock.vsftpd: `vsftpd.conf.j2`
    # uses `| ansible.builtin.ternary('YES', 'NO')` throughout (Ansible allows a filter to be referenced by its FQCN, exactly like
    # a module, resolving to the same filter registered under its bare
    # trailing name) - Crinja's own filter-name grammar only ever
    # expected a single bare IDENTIFIER after `|`, so any dotted filter
    # name crashed the whole template render ("Unexpected POINT")
    # instead of resolving like a plain `| ternary(...)` call.
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ true | ansible.builtin.ternary('YES', 'NO') }}").must_equal("YES")
    renderer.render("{{ false | ansible.builtin.ternary('YES', 'NO') }}").must_equal("NO")
  end

  it "ternary returns the third (none_val) argument for a null condition, like Ansible" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ none | ternary('YES', 'NO', 'N/A') }}").must_equal("N/A")
    renderer.render("{{ none | ternary('YES', 'NO') }}").must_equal("NO")
  end

  it "renders a comma directly after a no-parens filter inside a call's arguments" do
    # Real bug found benchmarking rolehippie.nullmailer (round 811337):
    # its `remotes.j2` contains an inline ternary whose true-branch is
    # `' --port=' + nullmailer_port | string` - Jinja2 binds `|`
    # tighter than binary `+`, so a COMMA legitimately lands directly
    # after the `string` filter's name, both inside a parenthesized call
    # argument list (`cond | ternary(' --port=' + port | string, '')`,
    # which template_action_plugin's own inline-ternary rewrite produces
    # for Crinja) and inside a bare tuple. Crinja's no-parenthesis call
    # grammar (Jinja2: at most ONE bare argument, like `is
    # divisibleby 3`) mistook that COMMA for the start of an implicit
    # argument and the whole template render died with
    # "Unexpected COMMA"; the argument list must end at the COMMA.
    v = Hash(String, JSON::Any).new
    v["nullmailer_host"] = JSON::Any.new("mail.example.com")
    v["nullmailer_port"] = JSON::Any.new(25)
    v["nullmailer_username"] = JSON::Any.new(nil)
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ (true) | ternary(' --port=' + nullmailer_port | string, '') }}").must_equal(" --port=25")
    # ansible-core evaluates both ternary branches eagerly, so a None
    # operand in the unused branch still fails the render (live-verified:
    # "can only concatenate str (not \"NoneType\") to str").
    assert_raises(KrikriJinja::TemplateError) do
      renderer.render!("{{ (nullmailer_username is not none) | ternary(' --user=' + nullmailer_username, '') }}")
    end
    renderer.render("{{ ('a' | upper, 'z') }}").must_equal("['A', 'z']")
  end

  it "honors the style= positional argument for comment()" do
    # Real bug found benchmarking robertdebock.php: `{{ "..." |
    # comment('c') }}` (php.ini.j2's own header) previously ignored the
    # style argument entirely (only `decoration=` was ever read) and
    # always fell back to the "plain" "#"-style border regardless of
    # style, producing a silently wrong (not crashing) comment banner -
    # Ansible's own `comment()` supports 'plain'/'erlang'/'c'/
    # 'cblock'/'xml', each with its own decoration and (for cblock/xml)
    # distinct begin/end border lines.
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ 'Ansible managed' | comment('c') }}").must_equal("//\n// Ansible managed\n//")
    renderer.render("{{ 'Ansible managed' | comment('erlang') }}").must_equal("%\n% Ansible managed\n%")
    renderer.render("{{ 'Ansible managed' | comment('cblock') }}").must_equal("/*\n *\n * Ansible managed\n *\n */")
    renderer.render("{{ 'Ansible managed' | comment('xml') }}").must_equal("<!--\n -\n - Ansible managed\n -\n-->")
  end

  it "treats an empty string as falsy in 'and', matching real Python/Jinja2 truthiness" do
    # Real bug found benchmarking geerlingguy.kibana's own kibana.yml.j2:
    # `{% if kibana_elasticsearch_username and kibana_elasticsearch_
    # password %}` (both default to "") - Crinja's own Value#truthy?
    # only special-cased false/0/nil/undefined, so an empty string was
    # truthy, and And/Or's own `op1.truthy? && op2.call.truthy?` always
    # collapsed to true here - the rendered file had a LIVE (wrong)
    # `elasticsearch.username: ""` pair instead of Ansible's own
    # commented-out `{% else %}` placeholder. Verified directly against
    # real Python's own jinja2.Environment, not just the real host.
    v = Hash(String, JSON::Any).new
    v["a"] = JSON::Any.new("")
    v["b"] = JSON::Any.new("")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({% if a and b %}T{% else %}F{% endif %})).must_equal("F")
  end

  it "renders a bare boolean as Python-style 'True'/'False', not Crystal's lowercase" do
    # Real bug found benchmarking geerlingguy.supervisor's own
    # supervisord.conf.j2: `nodaemon = {{ supervisor_nodaemon }}`
    # (default `false`) rendered "nodaemon = false" - Ansible's own
    # rendered file (verified directly against ansible-playbook)
    # reads "nodaemon = False", Python's str(bool) capitalization.
    # Crinja's own Finalizer had no Bool-specific stringify overload and
    # fell through to Crystal's native lowercase Bool#to_s.
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ true }}").must_equal("True")
    renderer.render("{{ false }}").must_equal("False")
  end

  it "renders the to_json filter with Python's own ', '/': ' separators" do
    # Real bug found benchmarking geerlingguy.logstash's own 30-
    # elasticsearch-output.conf.j2: `hosts => {{
    # logstash_elasticsearch_hosts | to_json }}` - to_json was entirely
    # unimplemented, failing the whole template render. Python's own
    # json.dumps() (what Ansible's to_json filter wraps) defaults
    # to ", "/": " separators, not Crystal stdlib's compact ","/":" -
    # verified directly against Python's own json.dumps.
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ ["a", "b"] | to_json }})).must_equal(%(["a", "b"]))
    renderer.render(%({{ {"a": 1, "b": "two"} | to_json }})).must_equal(%({"a": 1, "b": "two"}))
  end

  it "renders the hash filter, Ansible's own filter" do
    # Real bug found benchmarking geerlingguy.supervisor's own
    # supervisord.conf.j2: `{SHA}{{ supervisor_password|hash('sha1') }}`
    # - Crinja raised "no filter with name \"hash\" registered", failing
    # the whole template render. Values verified against Python's own
    # hashlib.
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    renderer.render(%({{ "mysecret" | hash('sha1') }})).must_equal("e9fe51f94eadabf54dbf2fbbd57188b9abee436e")
    renderer.render(%({{ "mysecret" | hash }})).must_equal("e9fe51f94eadabf54dbf2fbbd57188b9abee436e")
    renderer.render(%({{ "mysecret" | hash('md5') }})).must_equal("06c219e5bc8378f3a8a3f83b4b7e4649")
  end

  it "honors \\1 backreferences in regex_replace's replacement string" do
    # Real bug found benchmarking devsec.hardening.ssh_hardening's own
    # `sshd_version_raw.stderr | regex_replace('.*_([0-9]*.[0-9]).*',
    # '\1')` (parsing `ssh -V`'s stderr down to a bare version number,
    # via an inline task param - the actual production code path for
    # that role goes through krikri's hand-rolled evaluator, covered
    # separately in filter_core_spec.cr/filter_engine_spec.cr; this
    # spec exercises the same backreference behavior through
    # JinjaRenderer as a convenience, not because that's this specific
    # historical bug's real code path). jinja_filters.cr used to
    # rewrite `\1`/`\2` replacement backreferences to `$1`/`$2` on the
    # mistaken assumption Crystal's String#gsub(Regex, String) used
    # Ruby-style `$`-backreferences - it doesn't special-case `$1` at
    # all, so the "translated" replacement was emitted completely
    # literally ("$1" instead of the captured "8.9"), and every
    # downstream `is version(...)` gate depending on the parsed value
    # evaluated wrong as a result.
    #
    # The replacement argument carries a SINGLE backslash in the template
    # source (`'\1'`, exactly what the devsec role writes): this shared
    # environment renders inline task params, where ansible-core
    # 2.19 passes string-literal escapes through verbatim (its own
    # AnsibleLexer doubles every backslash before Jinja's decode step),
    # so the filter receives the literal characters `\1` - a working
    # backreference. (crystal-play-0.9.52 briefly required doubling the
    # backslash here because the lexer then decoded every inline literal
    # with full unicode-escape semantics, turning a bare `\1` into an
    # octal control character; crystal-play-0.9.58's
    # verbatim_expression_strings restored the real-Ansible inline
    # behavior and made the doubled form produce the literal text `\1`
    # instead of the captured group.) The full-decode semantics remain
    # correct for real `.j2` template FILES, which render through
    # TemplateActionPlugin's own per-render environment instead of this
    # one.
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    renderer.render(
      %({{ "OpenSSH_8.9p1 Ubuntu-3, OpenSSL 3.0.2 15 Mar 2022" | regex_replace('.*_([0-9]*.[0-9]).*', '\\1') }})
    ).must_equal("8.9")
  end

  it "renders to_nice_yaml, Ansible's own pretty-YAML filter" do
    # Real bug found benchmarking cloudalchemy.prometheus's own alerting-
    # rules template: `{{ prometheus_alert_rules | to_nice_yaml(indent=2,
    # sort_keys=False) }}` - to_nice_yaml was entirely unimplemented,
    # Crinja raised "no filter with name \"to_nice_yaml\" registered",
    # failing the whole template render (all-or-nothing).
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ [{"name": "x", "rules": ["a", "b"]}] | to_nice_yaml }})).must_equal(
      "-   name: x\n    rules:\n    - a\n    - b\n"
    )
  end

  it "sorts to_nice_yaml's own mapping keys by default, honors sort_keys=False" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ {"b": 1, "a": 2} | to_nice_yaml }})).must_equal("a: 2\nb: 1\n")
    renderer.render(%({{ {"b": 1, "a": 2} | to_nice_yaml(sort_keys=False) }})).must_equal("b: 1\na: 2\n")
  end

  it "renders an empty dict as {} for to_nice_yaml/to_yaml, not a stray '--- {}' doc marker" do
    # Real bug found benchmarking cloudalchemy.cortex's own config
    # template: an empty dict section rendered as "--- {}" instead of
    # "{}" - Crystal's YAML::Any#to_yaml emits an empty hash inline
    # ("--- {}\n"), not on its own line ("---\n"), so the old
    # `.sub(/\A---\n/, "")` never matched and left the doc-start marker
    # in the output. That stray "--- " broke Cortex's own YAML parser
    # ("cannot unmarshal !!str `--- {}`"), crash-looping the service.
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ {} | to_nice_yaml }})).must_equal("{}\n")
    renderer.render(%({{ {} | to_yaml }})).must_equal("{}\n")
  end

  it "b64encode/b64decode round-trip in a .j2 template" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ "hello world" | b64encode }})).must_equal("aGVsbG8gd29ybGQ=")
    renderer.render(%({{ "aGVsbG8gd29ybGQ=" | b64decode }})).must_equal("hello world")
  end

  it "from_json parses a JSON string into a real dict usable by dotted access" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ ('{"a": 1}' | from_json).a }})).must_equal("1")
  end

  it "from_yaml parses a YAML string into a real dict" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ ("a: 1\nb: 2\n" | from_yaml).b }})).must_equal("2")
  end

  it "from_yaml passes an already-structured (non-string) value through unchanged, matching Ansible" do
    # Found via christiangda.awscli_configure: `awscliconf_valid_
    # credentials_file | from_yaml`, where that variable had already
    # resolved to a real list (from a role default, not a literal YAML
    # string). Ansible's own from_yaml filter (unlike from_json,
    # confirmed live against ansible-core 2.19.12) only calls
    # yaml.safe_load when its input IS a string - any other type
    # returns as-is. Stringifying a real list/dict to Python-repr text
    # first (single-quoted) and feeding THAT to a YAML parser
    # incorrectly raised "invalid YAML input" instead.
    v = Hash(String, JSON::Any).new
    v["mylist"] = JSON.parse(%([{"a": 1}]))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ mylist | from_yaml }})).must_equal("[{'a': 1}]")
  end

  it "renders to_yaml, Ansible's own filter (sorted keys, block style)" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ {"b": 1, "a": 2} | to_yaml }})).must_equal("{a: 2, b: 1}\n")
  end

  it "checksum computes a sha1 hex digest" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ "hello" | checksum }})).must_equal("aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d")
  end

  it "union combines two lists preserving order and dedup" do
    v = Hash(String, JSON::Any).new
    v["other"] = JSON.parse(%([2, 3, 4]))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ [1, 2, 3] | union(other) }})).must_equal("[1, 2, 3, 4]")
  end

  it "renders is subset / is superset / is contains, Ansible's own tests" do
    v = Hash(String, JSON::Any).new
    v["small"] = JSON.parse(%(["a", "b"]))
    v["big"] = JSON.parse(%(["a", "b", "c"]))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({% if small is subset(big) %}yes{% else %}no{% endif %})).must_equal("yes")
    renderer.render(%({% if big is subset(small) %}yes{% else %}no{% endif %})).must_equal("no")
    renderer.render(%({% if big is superset(small) %}yes{% else %}no{% endif %})).must_equal("yes")
    renderer.render(%({% if big is contains("c") %}yes{% else %}no{% endif %})).must_equal("yes")
    renderer.render(%({% if big is contains("z") %}yes{% else %}no{% endif %})).must_equal("no")
  end

  it "renders lookup('env', ...) in a real .j2 template" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    ENV["CRYSTAL_ANSIBLE_SPEC_CRINJA_LOOKUP_ENV"] = "hello"
    renderer.render(%({{ lookup('env', 'CRYSTAL_ANSIBLE_SPEC_CRINJA_LOOKUP_ENV') }})).must_equal("hello")
    ENV.delete("CRYSTAL_ANSIBLE_SPEC_CRINJA_LOOKUP_ENV")
  end

  it "renders lookup('vars', name) as an indirect variable lookup" do
    v = Hash(String, JSON::Any).new
    v["env_prod_port"] = JSON::Any.new(8080_i64)
    v["target_env"] = JSON::Any.new("prod")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ lookup('vars', 'env_' + target_env + '_port') }})).must_equal("8080")
  end

  it "renders lookup('file', path) reading a controller-side file" do
    path = PluginSpecHelper.tmp_path("crinja_lookup_file_test.txt")
    Dir.mkdir_p(File.dirname(path))
    File.write(path, "secret-content\n")

    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ lookup('file', '#{path}') }})).must_equal("secret-content")
  end

  it "raises on lookup('file', path) for a missing file, and renders None under errors=ignore" do
    # Real ansible's file lookup fails the task's arg finalization when
    # the file cannot be read ("The lookup plugin 'file' failed: Unable
    # to access ..."), for every path reaching the engine - including a
    # var whose value is itself a template (russia9.initial_server_
    # setup's `key: "{{ ssh_key }}"`, issue #829), which used to render
    # null and succeed the task here. The generic errors='ignore' mode
    # carries on with None instead (live-verified vs 2.19.11).
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    missing = PluginSpecHelper.tmp_path("crinja_lookup_file_missing_spec.pub")

    assert_raises_message(Krikri::PythonLookupRunner::LookupError, "The lookup plugin 'file' failed: Unable to access the file '#{missing}': File not found. Use -vvvvv to see paths searched.") do
      renderer.render(%({{ lookup('file', '#{missing}') }}))
    end
    renderer.render(%({{ lookup('file', '#{missing}', errors='ignore') }})).must_equal("")
  end

  it "raises on a filter plugin's own TypeError inside a rendered template instead of giving back its source" do
    # Anthony25.kubernetes-ampache (issue #1984): the role's
    # configmap.yml.j2 indents `kubernetes_ampache_config`, a role default
    # declared with no value, so real ansible stops the with_items: loop on
    # that entry with "The filter plugin 'ansible.builtin.indent' failed:
    # unsupported operand type(s) for +=: 'NoneType' and 'str'". The
    # lenient give-back-the-text fallback here handed back the file's own
    # `{{ ... }}` source instead, so the loop item became that literal
    # template and a LATER entry's failure was the one reported.
    dir = PluginSpecHelper.tmp_path("template_lookup_indent_null_spec")
    Dir.mkdir_p(dir)
    path = File.join(dir, "configmap.yml.j2")
    File.write(path, "  ampache.cfg.php: |\n    {{ ampache_config|indent }}\n")

    v = Hash(String, JSON::Any).new
    v["ampache_config"] = JSON::Any.new(nil)
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    expected = "The filter plugin 'ansible.builtin.indent' failed: unsupported operand type(s) for +=: 'NoneType' and 'str'"

    assert_raises_message(Krikri::PythonLookupRunner::LookupError, expected) do
      renderer.render(%({{ lookup('template', '#{path}') }}))
    end
    # The hand-rolled evaluator's own lookup path must not degrade the
    # render to the literal "undefined" sentinel either.
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::FilterPluginError, expected) do
      evaluator.evaluate("lookup('template', '#{path}')")
    end
  end

  it "wraps a rejected do_indent keyword as the filter plugin's failure" do
    # Rheinwerk.update_consul_config (issue #2207): services.json.j2 calls
    # `indent(width=2, indentfirst=False)`, a keyword Jinja 3 dropped, so
    # real ansible's CPython refuses the call and the task dies with the
    # filter-plugin wrapper around that TypeError. The wrapper is what the
    # template action plugin reports as a crash failure over the .j2 file.
    dir = PluginSpecHelper.tmp_path("template_lookup_indent_indentfirst_spec")
    Dir.mkdir_p(dir)
    path = File.join(dir, "services.json.j2")
    File.write(path, %Q({\n  "services":\n  {{ services|to_nice_json(indent=2)|indent(width=2,indentfirst=False)}}\n}\n))

    v = Hash(String, JSON::Any).new
    v["services"] = JSON.parse(%([{"name": "redis"}]))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    expected = "The filter plugin 'ansible.builtin.indent' failed: do_indent() got an unexpected keyword argument 'indentfirst'"

    assert_raises_message(Krikri::PythonLookupRunner::LookupError, expected) do
      renderer.render(%({{ lookup('template', '#{path}') }}))
    end
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Krikri::FilterPluginError, expected) do
      evaluator.evaluate("lookup('template', '#{path}')")
    end
  end

  it "renders lookup('pipe', command) running a local shell command" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ lookup('pipe', 'echo hello-from-pipe') }})).must_equal("hello-from-pipe")
  end

  it "strips ALL trailing whitespace from lookup('pipe', ...) output, not just one newline" do
    # ansible's pipe.py returns `to_text(stdout).rstrip()`: a command
    # printing a blank line (`printf "x\n\n"`) or trailing spaces
    # (`printf "x  \t\n"`) yields "x" there. `chomp` left "x\n" and
    # "x  \t\n" behind (issue #1488).
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ lookup('pipe', 'printf "x\\n\\n"') }})).must_equal("x")
    renderer.render(%({{ lookup('pipe', 'printf "x  \\t\\n"') }})).must_equal("x")
  end

  it "raises on lookup('lines'/'pipe', ...) with a failing command, and renders None under errors=ignore" do
    # Real ansible's pipe.py and lines.py both RAISE on a non-zero exit
    # ("The lookup plugin '<name>' failed: lookup_plugin.<name>(<cmd>)
    # returned <rc>"), failing the task. The engine copies used to
    # return None here, so a failing with_lines: loop source
    # (tksarah.fetch-files's cat of a missing filelist, issue #866)
    # hit the executor's generic "failed or is not available for this
    # loop source" message instead of ansible's own. The generic
    # errors='ignore' mode carries on with None instead (rendered
    # empty, live-verified vs 2.19.11).
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    assert_raises_message(Krikri::PythonLookupRunner::LookupError, "The lookup plugin 'lines' failed: lookup_plugin.lines(exit 3) returned 3") do
      renderer.render(%({{ lookup('lines', 'exit 3') }}))
    end
    assert_raises_message(Krikri::PythonLookupRunner::LookupError, "The lookup plugin 'pipe' failed: lookup_plugin.pipe(exit 3) returned 3") do
      renderer.render(%({{ lookup('pipe', 'exit 3') }}))
    end
    renderer.render(%({{ lookup('lines', 'exit 3', errors='ignore') }})).must_equal("")
    renderer.render(%({{ query('lines', 'echo one; echo two') | join(',') }})).must_equal("one,two")
  end

  it "renders lookup('template', path) rendering a local .j2 file against the calling template's own vars" do
    path = PluginSpecHelper.tmp_path("crinja_lookup_template_test.j2")
    Dir.mkdir_p(File.dirname(path))
    File.write(path, "value is {{ my_var }}\n")

    v = Hash(String, JSON::Any).new
    v["my_var"] = JSON::Any.new("computed")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ lookup('template', '#{path}') }})).must_equal("value is computed\n")
  end

  # ansible-core's template lookup renders through its strict-undefined
  # engine, so a file reading a variable nothing defines fails the task
  # ('kubernetes_netbox_cors_origin_whitelist' is undefined, issue #1512)
  # instead of rendering the empty value a lenient render produced.
  it "fails lookup('template', path) when the file reads an undefined variable" do
    path = PluginSpecHelper.tmp_path("crinja_lookup_template_undefined_spec.j2")
    Dir.mkdir_p(File.dirname(path))
    File.write(path, %(cors_origin_whitelist: "{{ no_such_var }}"\n))

    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    error = assert_raises(Krikri::TemplateRenderUndefinedError) do
      renderer.render(%({{ lookup('template', '#{path}') }}))
    end
    error.message.must_equal("'no_such_var' is undefined")
    error.template_path.must_equal(path)

    guarded = PluginSpecHelper.tmp_path("crinja_lookup_template_default_spec.j2")
    File.write(guarded, %(cors_origin_whitelist: "{{ no_such_var | default('') }}"\n))
    renderer.render(%({{ lookup('template', '#{guarded}') }})).must_equal(%(cors_origin_whitelist: ""\n))
  end

  it "renders lookup('template', path) as None when the render emits no output" do
    none_path = PluginSpecHelper.tmp_path("crinja_lookup_template_none_spec.j2")
    Dir.mkdir_p(File.dirname(none_path))
    File.write(none_path, "{% if false %}x{% endif %}\n")
    empty_expr_path = PluginSpecHelper.tmp_path("crinja_lookup_template_empty_expr_spec.j2")
    Dir.mkdir_p(File.dirname(empty_expr_path))
    File.write(empty_expr_path, "{{ '' }}\n")

    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.evaluate_value!("lookup('template', '#{none_path}')").must_be_nil
    renderer.evaluate_value!("lookup('template', '#{empty_expr_path}')").try(&.raw).must_equal("")
  end

  # Real find_file_in_search_path(variables, 'templates', term): a
  # RELATIVE lookup term resolves against the role's templates/ dir
  # first, then files/, then the role root - the previous files/-only
  # resolution returned nil for a role's own template and the nil
  # rendered as "undefined" into whatever consumed the lookup
  # (hifis.redis round 1300014: blockinfile wrote that literal into
  # /etc/redis/redis.conf, redis-server then failed "Bad directive").
  it "resolves a relative lookup('template', ...) term against the role's templates/ dir first" do
    role_dir = PluginSpecHelper.tmp_path("crinja_lookup_template_role_spec")
    Dir.mkdir_p(File.join(role_dir, "templates"))
    Dir.mkdir_p(File.join(role_dir, "files"))
    File.write(File.join(role_dir, "templates", "redis.conf.j2"), "from templates dir\n")
    File.write(File.join(role_dir, "files", "redis.conf.j2"), "from files dir\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ lookup('template', 'redis.conf.j2') }})).must_equal("from templates dir\n")
  end

  it "falls back to the role's files/ dir and role root for a relative lookup('template', ...) term" do
    role_dir = PluginSpecHelper.tmp_path("crinja_lookup_template_role_fallback_spec")
    Dir.mkdir_p(File.join(role_dir, "files"))
    File.write(File.join(role_dir, "files", "plain.txt"), "from files dir\n")
    File.write(File.join(role_dir, "root.txt"), "from role root\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ lookup('template', 'plain.txt') }})).must_equal("from files dir\n")
    renderer.render(%({{ lookup('template', 'root.txt') }})).must_equal("from role root\n")
  end

  it "renders lookup('template', path, template_vars=dict(...)) merging the kwarg's dict into the rendered template's own vars" do
    # Round 849, bimdata.ferm: Ansible's template lookup plugin
    # merges template_vars=dict(...) into the vars available to the
    # rendered template, ON TOP of the calling context's own vars. This
    # native Crinja :lookup path (jinja_filters.cr, independent of
    # ExpressionEvaluator#lookup_template which already had the
    # equivalent fix) ignored the kwarg entirely before, so a template
    # rendered this way saw app_name/var_type as undefined regardless
    # of which values were passed.
    path = PluginSpecHelper.tmp_path("crinja_lookup_template_vars_test.j2")
    Dir.mkdir_p(File.dirname(path))
    File.write(path, "{{ app_name }}-{{ var_type }}\n")

    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ lookup('template', '#{path}', template_vars=dict(app_name='myapp', var_type='prod')) }})).must_equal("myapp-prod\n")
  end

  it "strips a #jinja2: directive line from lookup('template', ...) output, same as the template: module" do
    path = PluginSpecHelper.tmp_path("crinja_lookup_template_directive_test.j2")
    Dir.mkdir_p(File.dirname(path))
    File.write(path, "#jinja2: lstrip_blocks: True\nvalue is {{ my_var }}\n")

    v = Hash(String, JSON::Any).new
    v["my_var"] = JSON::Any.new("computed")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ lookup('template', '#{path}') }})).must_equal("value is computed\n")
  end

  it "resolves namespace()-accumulated items through a nested lookup('template', ..., template_vars=dict(...)) round-trip via to_json/from_json" do
    # Full bimdata.ferm shape (round849): defaults/main.yml pre-declares
    # `_ferm_rules: "{{ lookup('template', ..., template_vars=dict(...))
    #  | from_json }}"`, whose own template accumulates a result list via
    # `{% set ns = namespace(items=[]) %}` + `{% set _ =
    # ns.items.append(...) %}` inside a `{% for %}`, then emits `{{
    # ns.items | to_json }}`. Was broken by TWO separate bugs, now both
    # fixed: (1) this repo's own template_vars=/#jinja2: porting into
    # jinja_filters.cr's native :lookup "template" case (see the spec
    # above), and (2) two bugs in the vendored crinja fork itself
    # (weirdbricks/crinja tag crystal-play-0.9.21) - Resolver#
    # resolve_attribute's numeric-index fallback crashed with "Invalid
    # Int32: ..." on any non-numeric attribute miss (including
    # "append"), and Array had no crinja_call at all so .append()/
    # .extend() weren't implemented - see that fork's own PATCHES.md.
    path = PluginSpecHelper.tmp_path("crinja_namespace_lookup_template_test.j2")
    Dir.mkdir_p(File.dirname(path))
    File.write(path, <<-J2)
      {% set ns = namespace(items=[]) %}
      {% for varname in lookup('varnames', '^' ~ app_name ~ '_.*', wantlist=True) %}
      {% set _ = ns.items.append(varname) %}
      {% endfor %}
      {{ ns.items | to_json }}
      J2

    v = Hash(String, JSON::Any).new
    v["myapp_rule_one"] = JSON::Any.new("foo")
    v["myapp_rule_two"] = JSON::Any.new("bar")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    result = renderer.render(%({{ lookup('template', '#{path}', template_vars=dict(app_name='myapp')) }}))
    JSON.parse(result).as_a.map(&.as_s).sort!.must_equal(["myapp_rule_one", "myapp_rule_two"])
  end

  it "resolves the some_dict.update(other_dict) + re-reference idiom as a real dict, not a stringified fallback" do
    # Found round 755/753 (jtyr.nsswitch/jtyr.motd): both roles define a
    # config variable via `some_var: "{{ some_dict.update(other_dict)
    # }}{{ some_dict }}"` - call .update() purely for its mutating side
    # effect, discard its None return, then render the now-merged dict.
    # Ansible's templar preserves this as a genuine dict
    # (_AnsibleLazyTemplateDict); this engine's plain string-based
    # substitution used to coerce it to unparseable Python-repr text
    # instead, so a later `{% for key, val in some_var %}` (the
    # jtyr.motd/jtyr.nsswitch actual template shape, which iterates a
    # real dict with `.items()`) failed with "cannot unpack multiple
    # values of type Crinja::Value". See JinjaRenderer's own
    # UPDATE_THEN_REREAD_RE for the narrow, documented-shape-only fix
    # (not the full lazy-dict-templating architecture - see
    # KNOWN_MISSING.md).
    v = Hash(String, JSON::Any).new
    v["some_dict"] = JSON::Any.new({"a" => JSON::Any.new(1_i64), "b" => JSON::Any.new(2_i64)})
    v["other_dict"] = JSON::Any.new({"b" => JSON::Any.new(99_i64), "c" => JSON::Any.new(3_i64)})
    v["some_var"] = Krikri::VariableSubstitutor::JinjaRenderer.rerender_nested_templates(
      JSON::Any.new("{{ some_dict.update(other_dict) }}{{ some_dict }}"),
      Krikri::VarSubstitutor.new(vars: v)
    )

    # The shape real roles use (jtyr.motd's own templates/motd.j2:
    # `{% for key, value in item.items() %}`). Asserts the rendered
    # value is a real Crinja Dictionary (not a stringified fallback)
    # by iterating its pairs and producing the expected output.
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    result = renderer.render("{% for key, val in some_var.items() %}{{ key }}={{ val }} {% endfor %}")
    result.strip.must_equal("a=1 b=99 c=3")

    # The mutation is real and persists onto some_dict itself too,
    # matching Python's own in-place dict.update semantics.
    v["some_dict"].as_h["b"].as_i.must_equal(99)
    v["some_dict"].as_h["c"].as_i.must_equal(3)
  end

  it "recursively re-renders each merged dict's OWN values, not just the top-level merge" do
    # Real bug found via a live confirm-phase round against jtyr.nsswitch
    # on a real host (post-0.9.697): its real `nsswitch__default` isn't
    # a flat dict of plain scalars like the spec above - EVERY one of
    # its own values is itself a bare `{{ nsswitch_passwd }}`-style
    # indirection to a real list (`passwd: "{{ nsswitch_passwd }}"`,
    # etc.). The first version of the update()+re-reference fix merged
    # the RAW dict straight from the vars store without re-rendering
    # each value first, so the merged result still held the literal,
    # unrendered "{{ nsswitch_passwd }}" TEXT in every value. The
    # role's own template.j2 then did `{{ val | join(' ') }}` on that
    # literal string, which iterated its individual CHARACTERS instead
    # of the real list - no error, no failed task, just a silently
    # corrupted /etc/nsswitch.conf, which broke NSS `passwd:`
    # resolution and `sudo` on the real test host outright. Confirmed
    # fixed live against the same host shape after this test was added.
    v = Hash(String, JSON::Any).new
    v["nsswitch_passwd"] = JSON.parse(%(["files", "systemd"]))
    v["nsswitch_group"] = JSON.parse(%(["files", "systemd"]))
    v["nsswitch__default"] = JSON::Any.new({
      "passwd" => JSON::Any.new("{{ nsswitch_passwd }}"),
      "group"  => JSON::Any.new("{{ nsswitch_group }}"),
    })
    v["nsswitch__custom"] = JSON::Any.new(Hash(String, JSON::Any).new)
    v["nsswitch_config"] = Krikri::VariableSubstitutor::JinjaRenderer.rerender_nested_templates(
      JSON::Any.new("{{ nsswitch__default.update(nsswitch__custom) }}{{ nsswitch__default }}"),
      Krikri::VarSubstitutor.new(vars: v)
    )

    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    result = renderer.render("{% for key, val in nsswitch_config.items() | sort %}{{ key }}: {{ val | join(' ') }}\n{% endfor %}")
    result.must_equal("group: files systemd\npasswd: files systemd\n")
  end

  it "renders lookup('password', path) generating and persisting a password across renders" do
    path = PluginSpecHelper.tmp_path("crinja_lookup_password_test.txt")
    File.delete(path) if File.exists?(path)

    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    first = renderer.render(%({{ lookup('password', '#{path} length=8') }}))
    first.size.must_equal(8)

    second = renderer.render(%({{ lookup('password', '#{path} length=8') }}))
    second.must_equal(first)
    File.delete(path)
  end

  # Same `/dev/null` special case as the hand-rolled evaluator's own
  # spec - the two lookup implementations are independent, so the
  # regression has to be pinned in both.
  it "renders lookup('password', '/dev/null') as a fresh unsaved password" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    first = renderer.render(%({{ lookup('password', '/dev/null') }}))
    first.size.must_equal(20)

    second = renderer.render(%({{ lookup('password', '/dev/null') }}))
    second.wont_equal(first)

    renderer.render(%({{ lookup('password', '/dev/null length=12') }})).size.must_equal(12)
    File.size("/dev/null").must_equal(0)
  end

  it "renders lookup('url', ...) fetching lines from the controller, with and without wantlist" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ lookup('url', '#{CRINJA_URL_LOOKUP_BASE}/lines.txt') }}))
      .must_equal("line one,line two,line three")

    renderer.render(%({{ lookup('url', '#{CRINJA_URL_LOOKUP_BASE}/lines.txt', wantlist=True) | join(';') }}))
      .must_equal("line one;line two;line three")
  end

  it "renders lookup('url', ...) following a redirect, matching how GitHub serves release assets" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ lookup('url', '#{CRINJA_URL_LOOKUP_BASE}/redirect.txt') }}))
      .must_equal("line one,line two,line three")
  end

  it "renders lookup('first_found', {...}) picking the first existing files: entry under paths:" do
    role_dir = PluginSpecHelper.tmp_path("crinja_first_found_role_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "Debian.yml"), "found: debian\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    v["distro"] = JSON::Any.new("Debian")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    result = renderer.render(%({{ lookup('first_found', {'files': ['{{ distro }}.yml', 'default.yml'], 'paths': ['vars']}) }}))
    result.must_equal(File.join(role_dir, "vars", "Debian.yml"))
  end

  it "accepts a fully-qualified lookup plugin name, not just the bare one" do
    # Same fix as ExpressionEvaluator's identical spec - see that one for
    # the full juju4.* rationale. This engine's own `case lookup_type` in
    # jinja_filters.cr's :lookup function had the identical bare-name-only
    # gap, independent of the plain-evaluator one above.
    role_dir = PluginSpecHelper.tmp_path("crinja_first_found_fqcn_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "Debian.yml"), "found: debian\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    result = renderer.render(%({{ lookup('ansible.builtin.first_found', {'files': ['Debian.yml'], 'paths': ['vars']}) }}))
    result.must_equal(File.join(role_dir, "vars", "Debian.yml"))
  end

  it "renders lookup('first_found', {...}) with a default paths: search order when omitted" do
    role_dir = PluginSpecHelper.tmp_path("crinja_first_found_default_paths_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "main.yml"), "found: default\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    result = renderer.render(%({{ lookup('first_found', {'files': ['main.yml']}) }}))
    result.must_equal(File.join(role_dir, "vars", "main.yml"))
  end

  it "renders lookup('first_found', {...}) finding an ABSOLUTE candidate directly" do
    # perdu.nagios's `{{ role_path }}/vars/...` candidate list (issue #1847):
    # ansible's path_dwim_relative_stack checks an absolute source against the
    # filesystem itself instead of joining it under a search root, so the
    # candidate is found even though no root leads to it.
    role_dir = PluginSpecHelper.tmp_path("crinja_first_found_absolute_spec")
    Dir.mkdir_p(File.join(role_dir, "vars"))
    File.write(File.join(role_dir, "vars", "main.yml"), "found: absolute\n")

    v = Hash(String, JSON::Any).new
    v["role_path"] = JSON::Any.new(role_dir)
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    result = renderer.render(
      %({{ lookup('first_found', {'files': ['#{role_dir}/vars/missing.yml', '#{role_dir}/vars/main.yml']}) }}))
    result.must_equal(File.join(role_dir, "vars", "main.yml"))
  end

  it "raises a clean error rendering first/last on a genuinely empty sequence, rather than silently rendering the raw template text" do
    v = Hash(String, JSON::Any).new
    v["mylist"] = JSON::Any.new([] of JSON::Any)
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    assert_raises_message(Exception, "No first item, sequence was empty.") { renderer.render!("{{ mylist | first }}") }
    assert_raises_message(Exception, "No last item, sequence was empty.") { renderer.render!("{{ mylist | last }}") }
  end

  it "leaves an undefined target's first filter lenient, matching the vendored library's own prior behavior" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ nonexistent_var | first | default('fallback') }})).must_equal("fallback")
  end

  it "path_join joins a list of path components, an absolute one resets" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ ["a", "b", "c.txt"] | path_join }})).must_equal("a/b/c.txt")
    renderer.render(%({{ ["a", "/b", "c.txt"] | path_join }})).must_equal("/b/c.txt")
  end

  it "splitext splits a path into [root, ext]" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ "/etc/foo.conf" | splitext }})).must_equal(%(['/etc/foo', '.conf']))
  end

  it "urldecode percent-decodes a string" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ "hello%20world" | urldecode }})).must_equal("hello world")
  end

  it "urlsplit returns a component when given one, the full dict otherwise" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ "https://example.com:8080/path" | urlsplit('hostname') }})).must_equal("example.com")
    renderer.render(%({{ "https://example.com:8080/path" | urlsplit('port') }})).must_equal("8080")
  end

  it "zip/zip_longest/product combine lists" do
    v = Hash(String, JSON::Any).new
    v["other"] = JSON.parse(%(["x", "y"]))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ [1, 2] | zip(other) }})).must_equal(%([[1, 'x'], [2, 'y']]))
    renderer.render(%({{ [1] | zip_longest(other, fillvalue="-") }})).must_equal(%([[1, 'x'], ['-', 'y']]))
    renderer.render(%({{ [1, 2] | product(other) }})).must_equal(%([[1, 'x'], [1, 'y'], [2, 'x'], [2, 'y']]))
  end

  it "zip_longest pads to the LONGEST list, N-way (pre-fix: always behaved as zip)" do
    # The old macro generated a runtime `:zip_longest == "zip_longest"`
    # comparison (a symbol against a string), which was always false -
    # template-side zip_longest silently behaved as zip. All shapes
    # live-verified against ansible-core 2.19.11.
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ [1, 2] | zip_longest([3], fillvalue="-") }})).must_equal(%([[1, 3], [2, '-']]))
    renderer.render(%({{ [1, 2] | zip_longest([3], '-') }})).must_equal(%([[1, 3, '-'], [2, None, None]]))
    renderer.render(%({{ [1] | zip([2], [3], [4]) }})).must_equal(%([[1, 2, 3, 4]]))
  end

  it "regex_escape escapes regex special characters" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ "1.2.3" | regex_escape }})).must_equal("1\\.2\\.3")
  end

  it "renders to_nice_json, sorted keys by default" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    # Real to_nice_json is json.dumps(indent=4, sort_keys=True) - 4-space.
    renderer.render(%({{ {"b": 1, "a": 2} | to_nice_json }})).must_equal(%({\n    "a": 2,\n    "b": 1\n}))
  end

  it "human_readable/human_to_bytes round-trip a byte count" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ 1024 | human_readable }})).must_equal("1.00 KB")
    renderer.render(%({{ "2GB" | human_to_bytes }})).must_equal((2_i64 * 1024 * 1024 * 1024).to_s)
  end

  it "md5/sha1 compute standalone hex digests" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ "hello" | md5 }})).must_equal("5d41402abc4b2a76b9719d911017c592")
    renderer.render(%({{ "hello" | sha1 }})).must_equal("aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d")
  end

  it "renders is exists/file/directory/link/link_exists/same_file, all against the CONTROLLER's filesystem" do
    file_path = PluginSpecHelper.tmp_path("crinja_path_test.txt")
    dir_path = PluginSpecHelper.tmp_path("crinja_path_test_dir")
    link_path = PluginSpecHelper.tmp_path("crinja_path_test_link")
    File.write(file_path, "content")
    Dir.mkdir_p(dir_path)
    File.delete(link_path) if File.exists?(link_path) || File.symlink?(link_path)
    File.symlink(file_path, link_path)

    v = Hash(String, JSON::Any).new
    v["f"] = JSON::Any.new(file_path)
    v["d"] = JSON::Any.new(dir_path)
    v["l"] = JSON::Any.new(link_path)
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({% if f is exists %}yes{% else %}no{% endif %})).must_equal("yes")
    renderer.render(%({% if f is file %}yes{% else %}no{% endif %})).must_equal("yes")
    renderer.render(%({% if d is directory %}yes{% else %}no{% endif %})).must_equal("yes")
    renderer.render(%({% if l is link %}yes{% else %}no{% endif %})).must_equal("yes")
    renderer.render(%({% if l is link_exists %}yes{% else %}no{% endif %})).must_equal("yes")
    renderer.render(%({% if f is same_file(f) %}yes{% else %}no{% endif %})).must_equal("yes")

    File.delete(link_path)
    File.delete(file_path)
    Dir.delete(dir_path)
  end

  # HOME (and the expandvars var below) are process-global, and ENV_MUTEX
  # only serializes serial-vs-serial: a non-serial test keeps reading them
  # right through the window (issue #1191). This one test therefore takes
  # the whole process for its window instead.
  describe "expanduser/expandvars from a substituted environment" do
    exclusive!

    it "expanduser/expandvars expand ~ and $VAR from the controller's environment" do
      v = Hash(String, JSON::Any).new
      renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
      original_home = ENV["HOME"]?
      ENV["HOME"] = "/home/testuser"
      begin
        renderer.render(%({{ "~/foo" | expanduser }})).must_equal("/home/testuser/foo")
        ENV["CRYSTAL_ANSIBLE_SPEC_CRINJA_EXPANDVAR"] = "hello"
        renderer.render(%({{ "v=$CRYSTAL_ANSIBLE_SPEC_CRINJA_EXPANDVAR" | expandvars }})).must_equal("v=hello")
      ensure
        ENV.delete("CRYSTAL_ANSIBLE_SPEC_CRINJA_EXPANDVAR")
        original_home ? (ENV["HOME"] = original_home) : ENV.delete("HOME")
      end
    end
  end

  it "normpath/relpath/commonpath mirror Python's os.path helpers" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ "a/./b/../c" | normpath }})).must_equal("a/c")
    renderer.render(%({{ "/a/b/c" | relpath("/a") }})).must_equal("b/c")
    renderer.render(%({{ ["/a/b/c", "/a/b/d"] | commonpath }})).must_equal("/a/b")
  end

  it "log/pow compute logarithms and powers" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ 8.0 | log(2) }})).must_equal("3.0")
    renderer.render(%({{ 2.0 | pow(10) }})).must_equal("1024.0")
  end

  it "to_uuid produces a deterministic UUID5" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    a = renderer.render(%({{ "hello" | to_uuid }}))
    b = renderer.render(%({{ "hello" | to_uuid }}))
    a.must_equal(b)
  end

  it "symmetric_difference/combinations/permutations" do
    v = Hash(String, JSON::Any).new
    v["other"] = JSON.parse(%([2, 3, 4]))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ [1, 2, 3] | symmetric_difference(other) }})).must_equal("[1, 4]")
    renderer.render(%({{ [1, 2, 3] | combinations(2) }})).must_equal("[[1, 2], [1, 3], [2, 3]]")
    renderer.render(%({{ [1, 2] | permutations }})).must_equal("[[1, 2], [2, 1]]")
  end

  it "rekey_on_member converts a list of dicts into a dict keyed by a field" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ ([{"name": "a", "v": 1}] | rekey_on_member("name")).a.v }})).must_equal("1")
  end

  it "extract indexes into a container using the piped value" do
    v = Hash(String, JSON::Any).new
    v["container"] = JSON.parse(%(["zero", "one", "two"]))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ 1 | extract(container) }})).must_equal("one")
  end

  it "extract reads a hash key from the piped value" do
    v = Hash(String, JSON::Any).new
    v["hostvars"] = JSON.parse(%({"host-a": {"node_ip": "10.0.0.1"}}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ "host-a" | extract(hostvars, "node_ip") }})).must_equal("10.0.0.1")
  end

  it "extract raises on a missing attribute even outside strict mode" do
    # Found in dirless-infra: `map('extract', hostvars, 'ansible_host')`
    # over hosts with no ansible_host silently rendered empty values
    # instead of raising, because HostVarsVarsDict#crinja_attribute only
    # raises under strict templating and a plain `{{ }}` render isn't
    # strict. Ansible's extract calls getattr on the container at
    # filter time and hard-fails the task with the HostVarsVars message
    # (verified live against ansible-core 2.19.11).
    v = Hash(String, JSON::Any).new
    v["hostvars"] = JSON.parse(%({"host-a": {"node_ip": "10.0.0.1"}}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    assert_raises_message(Exception, "object of type 'HostVarsVars' has no attribute 'ansible_host'") do
      # render! (not render) - #render's lenient give-back-the-text
      # fallback would swallow the raise; render! is the raising entry
      # point the strict/evaluate paths use.
      renderer.render!(%({{ ["host-a"] | map("extract", hostvars, "ansible_host") | list }}))
    end
  end

  it "extract words a plain dict's morekeys miss like Ansible" do
    v = Hash(String, JSON::Any).new
    v["mapping"] = JSON.parse(%({"x": {"a": 1}}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    assert_raises_message(Exception, "object of type 'dict' has no attribute 'b'") do
      renderer.render!(%({{ ["x"] | map("extract", mapping, "b") | list }}))
    end
  end

  it "extract answers a getitem miss with the undefined marker for a tolerant consumer" do
    # Ansible's extract is a bare `container[item]`, so Jinja's
    # Environment.getitem swallows the LookupError and answers the
    # undefined marker; only a consumer that USES the value fails
    # (live-verified vs 2.21.6: chrisvanmeer.certmonitor's
    # `map('extract', hostvars, 'expiring_certs') | select('defined') |
    # flatten | list` renders `[]` and the task is ok, issue #2340).
    v = Hash(String, JSON::Any).new
    v["hostvars"] = JSON.parse(%({"host-a": {"node_ip": "10.0.0.1"}}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render!(
      %({{ ["host-a"] | map("extract", hostvars, "expiring_certs") | select("defined") | flatten | list }})
    ).must_equal("[]")
  end

  it "dict.pop removes the key for the rest of the render" do
    # mila.syslog_ng's sources.conf.j2 strips comment fields with
    # `{% set _ = dic.pop('comment') %}` before its items() loop
    # (krikri issue #791): real ansible's dicts are dict subclasses, so
    # the call succeeds there and the removed key is gone from the
    # later iteration - the engine previously answered the attribute
    # with an undefined and failed the whole render.
    v = Hash(String, JSON::Any).new
    v["sources"] = JSON.parse(%({"net": [{"file": "/var/log/x", "comment": "hello"}]}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render!(%({% set _ = sources.net[0].pop('comment') %}{{ sources.net[0].keys() | join(',') }})).must_equal("file")
  end

  it "dict.pop of a missing key with no default fails with Python's KeyError text" do
    # Verified against ansible-core 2.19.11 + Jinja2 3.1.6: the task
    # fails with "Error rendering template: 'missing'" - KeyError's
    # str() is just the key's repr, not a "KeyError:" prefix.
    v = Hash(String, JSON::Any).new
    v["d"] = JSON.parse(%({"a": 1}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    assert_raises_message(Exception, "'missing'") do
      renderer.render!(%({{ d.pop('missing') }}))
    end
  end

  it "extract walks into lists and strings and indexes negatively (shared core)" do
    # Phase-3 slice 4 regression pins, live-verified against
    # ansible-core 2.19.11: the morekeys walk is the same getitem step
    # at every level (lists and strings int-index, negative indices
    # work) - the old Crinja copy only walked dicts.
    v = Hash(String, JSON::Any).new
    v["clist"] = JSON.parse(%(["zero", "one"]))
    v["scalar_str"] = JSON.parse(%("hello"))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ 0 | extract(clist, [0]) }})).must_equal("z")
    renderer.render(%({{ -1 | extract(clist) }})).must_equal("one")
    renderer.render(%({{ 1 | extract(scalar_str) }})).must_equal("e")
  end

  it "extract returns a hostvars host's dict intact when morekeys is absent" do
    # The old Crinja copy handed back the HostVarsVarsDict OBJECT, which
    # stringified into a Crinja value repr the moment the result crossed
    # back into JSON-shaped rendering. The shared core converts
    # host-scoped, so the dict stays a dict.
    v = Hash(String, JSON::Any).new
    v["hostvars"] = JSON.parse(%({"host-a": {"node_ip": "10.0.0.1"}}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ "host-a" | extract(hostvars) | dict2items | map(attribute="key") | list }})).must_equal("['node_ip']")
  end

  it "map(attribute='a.b') resolves a dotted path through nested dicts" do
    v = Hash(String, JSON::Any).new
    v["d"] = JSON.parse(%({"ansible_facts": {"q": {"y": 2}}}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ [d] | map(attribute='ansible_facts.q') | list }})).must_equal("[{'y': 2}]")
  end

  it "selectattr('a.b') resolves a dotted path through nested dicts" do
    # Issue #127: krikri-jinja's builtin selectattr looked up the literal
    # key "a.b" and never matched, so a following `first` failed with
    # "No first item, sequence was empty." where Ansible selects the
    # matching entries.
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ [{'a': {'b': 0}}, {'a': {'b': 1}}] | selectattr('a.b', 'equalto', 0) | list | length }})).must_equal("1")
  end

  it "selectattr('1.rc') treats an all-digit dotted segment as a list index" do
    # Jinja2's make_attrgetter converts an all-digit path segment to an
    # integer index: '1.rc' on [[1, {"rc": 0}]] reads the second list
    # element's "rc", not a dict key "1" (issue #127's zip shape).
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ [[1, {'rc': 0}]] | selectattr('1.rc', 'equalto', 0) | list | length }})).must_equal("1")
  end

  it "zip then selectattr then first picks the pair whose second element matches" do
    # Issue #127's exact shape: zip pairs each left element with its
    # right dict, selectattr('1.rc') follows the index-then-key path, and
    # `first` on the result must yield the same pair Ansible yields.
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ [1, 2] | zip([{'rc': 1}, {'rc': 0}]) | selectattr('1.rc', 'equalto', 0) | first }})).must_equal("[2, {'rc': 0}]")
  end

  it "rejectattr('a.b') resolves a dotted path through nested dicts" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ [{'a': {'b': 0}}, {'a': {'b': 1}}] | rejectattr('a.b', 'equalto', 0) | list | length }})).must_equal("1")
  end

  it "from_yaml_all parses a multi-document YAML string" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({{ ("a: 1\n---\nb: 2\n" | from_yaml_all)[1].b }})).must_equal("2")
  end

  it "vault/unvault round-trip through Ansible-vault ciphertext" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    encrypted = renderer.render(%({{ "plaintext" | vault("secret123") }}))
    expect(str_starts_with?(encrypted, "$ANSIBLE_VAULT;")).must_equal(true)
    v["ciphertext"] = JSON::Any.new(encrypted)
    renderer2 = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer2.render(%({{ ciphertext | unvault("secret123") }})).must_equal("plaintext")
  end

  it "renders is mount against the CONTROLLER's real mount table" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(%({% if "/" is mount %}yes{% else %}no{% endif %})).must_equal("yes")
  end

  it "renders is vault_encrypted / is vaulted_file / is urn" do
    v = Hash(String, JSON::Any).new
    v["ciphertext"] = JSON::Any.new(Krikri::Vault.encrypt("secret", "password123"))
    v["urn"] = JSON::Any.new("urn:isbn:0451450523")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({% if ciphertext is vault_encrypted %}yes{% else %}no{% endif %})).must_equal("yes")
    renderer.render(%({% if urn is urn %}yes{% else %}no{% endif %})).must_equal("yes")
  end

  it "renders is started/finished/reachable/unreachable on a registered result dict" do
    v = Hash(String, JSON::Any).new
    v["job"] = JSON.parse(%({"started": 1, "finished": 0}))
    v["conn"] = JSON.parse(%({"unreachable": true}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({% if job is started %}yes{% else %}no{% endif %})).must_equal("yes")
    renderer.render(%({% if job is finished %}yes{% else %}no{% endif %})).must_equal("no")
    renderer.render(%({% if conn is unreachable %}yes{% else %}no{% endif %})).must_equal("yes")
    renderer.render(%({% if conn is reachable %}yes{% else %}no{% endif %})).must_equal("no")
  end

  it "renders lookup('dict'/'list'/'items'/'together'/'nested'/'indexed_items'/'random_choice', ...) in a real .j2 template" do
    v = Hash(String, JSON::Any).new
    v["mydict"] = JSON.parse(%({"a": 1, "b": 2}))
    v["l1"] = JSON.parse(%([1, 2]))
    v["l2"] = JSON.parse(%(["x", "y"]))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    # mydict holds two keys, so the plain lookup() result stays the real
    # list - a single-key dict would unwrap to the one {key, value} dict
    # itself (issue #698), leaving no [0] to subscript.
    renderer.render(%({{ (lookup('dict', mydict))[0].key }})).must_equal("a")
    renderer.render(%({{ lookup('list', 1, 2) }})).must_equal("[1, 2]")
    renderer.render(%({{ lookup('items', l1, l2) }})).must_equal("[1, 2, 'x', 'y']")
    renderer.render(%({{ lookup('together', l1, l2) }})).must_equal("[[1, 'x'], [2, 'y']]")
    renderer.render(%({{ lookup('nested', ['a'], [1, 2]) }})).must_equal("[['a', 1], ['a', 2]]")
    renderer.render(%({{ lookup('indexed_items', l2) }})).must_equal("[[0, 'x'], [1, 'y']]")
    # random_choice picks one TERM, so this one-element list term IS the
    # choice and renders as the list itself (issue #2754).
    renderer.render(%({{ lookup('random_choice', ['only']) }})).must_equal("['only']")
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
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ lookup('dict', one) }})).must_equal("{'key': 'a', 'value': 1}")
    renderer.render(%({{ lookup('items', five) + 1 }})).must_equal("6")
    renderer.render(%({{ lookup('dict', two) | length }})).must_equal("2")
    renderer.render(%({{ query('dict', one) | length }})).must_equal("1")
  end

  it "renders lookup('lines'/'sequence'/'varnames', ...)" do
    v = Hash(String, JSON::Any).new
    v["nginx_port"] = JSON::Any.new(80_i64)
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    # A plain lookup() comma-joins the plugin's list result (live-verified
    # vs 2.21.6); query() keeps it as a list.
    renderer.render(%({{ lookup('lines', 'printf "a\\nb\\n"') }})).must_equal("a,b")
    renderer.render(%({{ query('lines', 'printf "a\\nb\\n"') }})).must_equal("['a', 'b']")
    renderer.render(%({{ lookup('sequence', 'start=1 end=3') }})).must_equal("1,2,3")
    renderer.render(%({{ query('sequence', 'start=1 end=3') }})).must_equal("['1', '2', '3']")
    renderer.render(%({{ lookup('varnames', '^nginx_') }})).must_equal("nginx_port")
    renderer.render(%({{ query('varnames', '^nginx_') }})).must_equal("['nginx_port']")
  end

  it "renders community.general's random_string by FQCN only" do
    # Issue #2762: the engine had no arm, so the FQCN failed as an unknown
    # plugin. The bare spelling does not resolve in real (ansible's lookup
    # loader only searches ansible.builtin plus its redirect table), so it
    # must keep failing as not-found.
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)

    # override_all pins the generated string to one character so the
    # comparison stays deterministic.
    renderer.render(%({{ query('community.general.random_string', length=4, override_all='x') }})).must_equal("['xxxx']")

    assert_raises_message(Krikri::PythonLookupRunner::LookupError,
      "The lookup plugin 'random_string' was not found.") do
      renderer.render(%({{ query('random_string') }}))
    end
  end

  it "renders community.general's merge_variables by FQCN only" do
    # Issue #2763: same missing engine arm, plus the bare spelling not
    # resolving. The plugin returns one element, so query() keeps [result]
    # and a plain lookup() unwraps it.
    v = Hash(String, JSON::Any).new
    v["x_a"] = JSON.parse(%({"a": 1}))
    v["x_b"] = JSON.parse(%({"b": 2}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ lookup('community.general.merge_variables', '^x_') }})).must_equal("{'a': 1, 'b': 2}")
    renderer.render(%({{ query('community.general.merge_variables', '^x_') }})).must_equal("[{'a': 1, 'b': 2}]")

    assert_raises_message(Krikri::PythonLookupRunner::LookupError,
      "The lookup plugin 'merge_variables' was not found.") do
      renderer.render(%({{ query('merge_variables', '^x_') }}))
    end
  end

  it "fails community.general's merge_variables on an overlapping key unless override says so" do
    # Issue #2799: the default override=error must fail the merge, and this
    # engine arm has to pass the option through like the hand-rolled one.
    v = Hash(String, JSON::Any).new
    v["x_a"] = JSON.parse(%({"a": 1}))
    v["x_b"] = JSON.parse(%({"b": 2}))
    v["x_c"] = JSON.parse(%({"a": 3}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    assert_raises_message(Krikri::PythonLookupRunner::LookupError,
      "The lookup plugin 'community.general.merge_variables' failed: The key 'a' with value '1' will be overwritten with value '3' from 'x_c.a'") do
      renderer.render(%({{ query('community.general.merge_variables', '^x_') }}))
    end
    renderer.render(%({{ query('community.general.merge_variables', '^x_', override='ignore') }})).must_equal("[{'a': 3, 'b': 2}]")
  end

  it "renders lookup('subelements'/'csvfile'/'ini'/'unvault', ...)" do
    v = Hash(String, JSON::Any).new
    v["users"] = JSON.parse(%([{"name": "alice", "groups": ["a"]}]))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    # One source dict with one child group = one [parent, child] pair -
    # a non-string element, so a plain lookup() unwraps to the pair
    # itself (issue #698) and the child is pair[1], not pair[0][1].
    renderer.render(%({{ lookup('subelements', users, 'groups')[1] }})).must_equal("a")

    csv_path = PluginSpecHelper.tmp_path("crinja_lookup_csvfile_test.csv")
    File.write(csv_path, "bob,designer\n")
    renderer.render(%({{ lookup('csvfile', 'bob file=#{csv_path} delimiter=, col=1') }})).must_equal("designer")
    # The engine path shares the hand-rolled plugin: TAB by default, one
    # value per term, keycol/default honoured (issues #2747/#2748).
    renderer.render(%({{ lookup('csvfile', 'bob file=#{csv_path} col=0') }})).must_equal("[]")
    renderer.render(%({{ query('csvfile', 'bob file=#{csv_path} delimiter=, col=1', 'bob file=#{csv_path} delimiter=, col=0') }})).must_equal("['designer', 'bob']")
    renderer.render(%({{ lookup('csvfile', 'zz file=#{csv_path} delimiter=, default=none') }})).must_equal("none")
    renderer.render(%({{ lookup('csvfile', 'designer file=#{csv_path} delimiter=, keycol=1 col=0') }})).must_equal("bob")

    ini_path = PluginSpecHelper.tmp_path("crinja_lookup_ini_test.ini")
    File.write(ini_path, "[db]\nport = 5432\n")
    renderer.render(%({{ lookup('ini', 'port section=db file=#{ini_path}') }})).must_equal("5432")
    renderer.render(%({{ lookup('ini', 'PORT section=db file=#{ini_path}') }})).must_equal("5432")
    renderer.render(%({{ lookup('ini', 'port section=db file=#{ini_path}', 'port section=db file=#{ini_path}') }})).must_equal("5432,5432")
    assert_raises_message(KrikriJinja::TemplateError, "No section 'nope'") do
      renderer.evaluate_value!("lookup('ini', 'port section=nope file=#{ini_path}')")
    end

    unvault_path = PluginSpecHelper.tmp_path("crinja_lookup_unvault_test.txt")
    with_vault do
      File.write(unvault_path, Krikri::Vault.encrypt("hidden", "pw123"))
      Krikri::Vault.password = "pw123"
      renderer.render(%({{ lookup('unvault', '#{unvault_path}') }})).must_equal("hidden")
    end
  end

  # ansible's subelements lookup POPS the subkey out of each parent before
  # yielding rows (`sublist = subvalue.pop(subkey, [])`), so every row's
  # parent arrives without it while the registered variable keeps it:
  # RedHatOfficial.rhel9_cis_server_l1's
  # `q('ansible.builtin.subelements', found_init_files.results, 'files', ...)`
  # printed the find result's `files` list inside each item here and not under
  # ansible-playbook (issue #2280).
  it "pops the subelements subkey out of each row's parent, leaving the variable whole" do
    v = Hash(String, JSON::Any).new
    v["found"] = JSON.parse(%({"results": [{"key": "rocky", "files": [{"path": "/home/rocky/.bashrc"}]}]}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    rendered = renderer.evaluate_value!("query('ansible.builtin.subelements', found.results, 'files', {'skip_missing': True})")
    rows = rendered ? rendered.as_a : [] of JSON::Any
    rows.size.must_equal(1)
    parent = rows[0].as_a[0]
    parent.as_h.has_key?("files").must_equal(false)
    parent.as_h["key"].as_s.must_equal("rocky")
    rows[0].as_a[1].as_h["path"].as_s.must_equal("/home/rocky/.bashrc")
    v["found"].as_h["results"].as_a[0].as_h.has_key?("files").must_equal(true)
  end

  # Same missing-file contract as the hand-rolled evaluator's ini lookup
  # (issue #774): the engine-side arm must fail too, not answer nil - the
  # engine wraps the plugin's own error into a Runtime TemplateError that
  # keeps the message.
  it "fails the engine's lookup('ini', ...) on a missing file" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    assert_raises_message(KrikriJinja::TemplateError, "Invalid filename None.") do
      renderer.evaluate_value!("query('ini', 'k type=properties file=#{PluginSpecHelper.tmp_path("no_such_ini_774.conf")}')")
    end
  end

  it "type_debug returns Python's own type name" do
    # Real bug found benchmarking robertdebock.httpd's own assert.yml:
    # `httpd_additionnal_modules | type_debug == "list"` - entirely
    # unimplemented, so the assert failed outright regardless of the
    # variable's actual (correct) type.
    v = Hash(String, JSON::Any).new
    v["mylist"] = JSON.parse(%(["a", "b"]))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ mylist | type_debug }}").must_equal("list")
    renderer.render(%({{ "x" | type_debug }})).must_equal("str")
    renderer.render("{{ 5 | type_debug }}").must_equal("int")
  end

  it "password_hash produces a real crypt(3) hash" do
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    result = renderer.render(%({{ "secret" | password_hash('sha512') }}))
    expect(str_starts_with?(result, "$6$")).must_equal(true)
    result.wont_include("secret")
  end

  it "renders a whitespace-trim marker on an expression tag (not just a block tag)" do
    # Real bug found benchmarking prometheus.prometheus._common's own
    # vars/main.yml: `{{ (...) -}}` (a `-}}` trim marker directly on a
    # `{{ }}` output tag) - the vendored Crinja shard's own expression
    # lexer mistokenized the trailing "-" as a literal minus OPERATOR
    # rather than a trim marker, corrupting `'x' -}}` into `'x' -
    # <undefined>`, rendering the literal text "undefined" instead of
    # "x". The block-tag form (`{%- if x -%}`) already worked correctly;
    # only the expression-tag form was broken.
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%(a{{ 'x' -}}b)).must_equal("axb")
    renderer.render(%(a{{- 'x' }}b)).must_equal("axb")
  end

  it "supports Jinja2's native inline ternary (`X if COND else Y`), entirely unimplemented before" do
    # Real bug found benchmarking prometheus.prometheus._common's own
    # vars/main.yml: the vendored Crinja shard's parser had NO grammar
    # rule for Jinja2/Python's inline conditional expression at all -
    # `{{ 'a' if x else 'b' }}` failed outright ("expression was not
    # fully parsed"), and the parenthesized form `{{ ('a' if x else 'b')
    # }}` failed differently ("Expected RIGHT_PAREN, got IDENTIFIER").
    # Note: unrelated to the separate `| ternary(...)` FILTER this
    # codebase already implements (jinja_filters.cr) - that's Ansible's
    # own filter syntax, a different construct from Jinja2's native
    # inline `if`/`else` expression fixed here.
    v = Hash(String, JSON::Any).new
    v["x"] = JSON::Any.new(true)
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render(%({{ 'a' if x else 'b' }})).must_equal("a")
    renderer.render(%({{ ('a' if x else 'b') }})).must_equal("a")

    v["x"] = JSON::Any.new(false)
    renderer2 = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer2.render(%({{ 'a' if x else 'b' }})).must_equal("b")
  end

  it "renders the exact real-world block-tag + parenthesized-ternary + is-test combination" do
    v = Hash(String, JSON::Any).new
    v["pkg_mgr"] = JSON::Any.new("apt")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    result = renderer.render(%({% if pkg_mgr == 'apt' %}{{ ('python-apt' if (1 is number) else 'python3-apt') -}}{% else %}{% endif %}))
    result.must_equal("python-apt")
  end

  it "still renders correctly when the trim-marker fix runs alongside real {% %} block tags" do
    v = Hash(String, JSON::Any).new
    v["pkg_mgr"] = JSON::Any.new("apt")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    result = renderer.render(%({% if pkg_mgr == 'apt' %}{{ 'python3-apt' -}}{% else %}{% endif %}))
    result.must_equal("python3-apt")
  end

  it "does not blow up combinatorially when a {% %}-block-tag var sits alongside a large nested-facts-shaped var context" do
    # Real bug found live-verifying round 22 (the Crinja step-5
    # convergence work): prometheus.prometheus.node_exporter, going
    # through _common role's own vars/main.yml, has one var -
    # `_common_dependencies` - whose value is pure `{% if %}...{%
    # endif %}` block tags (no `{{ }}`). Re-templating it re-entered
    # `#prepare_crinja_vars`, which re-walks ALL of `@vars` (including
    # deeply nested `ansible_facts`, via `rerender_nested_templates`'s
    # own Array/Hash recursion, added for the geerlingguy.postgresql
    # nested-list bug) - and since `@vars` never changes, found the
    # SAME block-tag var still raw and recursed again.
    # `@@block_tag_escalation_depth`'s cap of 50 bounds the RECURSION
    # DEPTH, but each of those 50 levels re-walks the entire nested
    # var context from scratch, so real-world `ansible_facts` (hundreds
    # of nested leaf strings from a live `setup` module gather) turned
    # a cheap single re-template into 50x that walk - pegged a CPU
    # core indefinitely in practice (observed >30s with zero progress)
    # long before the depth cap was reached. This spec mirrors that
    # shape (one block-tag var + a facts-sized nested var context) and
    # must complete promptly, not hang.
    # Mirrors prometheus.prometheus._common's own real vars/main.yml
    # (trimmed to the entries that matter for this shape) - other
    # {{ }}-templated vars in the same scope, referencing filters/
    # lookups of their own, are what turned the bounded recursion
    # depth into real wall-clock cost.
    v = Hash(String, JSON::Any).new
    v["ansible_facts"] = JSON.parse(%({"pkg_mgr":"apt","python_version":"3.10"}))
    v["ansible_parent_role_names"] = JSON.parse(%(["prometheus.prometheus.node_exporter"]))
    v["ansible_collection_name"] = JSON::Any.new("prometheus.prometheus")
    v["_common_dependencies"] = JSON::Any.new(
      %({% if (ansible_facts['pkg_mgr'] == 'apt') %}{{ ('python-apt' if ansible_facts['python_version'] is version('3', '<') else 'python3-apt') -}}{% else %}{% endif %})
    )
    v["_common_binary_name"] = JSON::Any.new(%({{ __common_binary_basename }}))
    v["_common_service_name"] = JSON::Any.new(%({{ __common_parent_role_short_name }}))
    v["_common_binary_url"] = JSON::Any.new("")
    v["__common_binary_basename"] = JSON::Any.new(%({{ _common_binary_url | urlsplit('path') | basename }}))
    v["__common_parent_role_short_name"] = JSON::Any.new(
      %({{ ansible_parent_role_names | first | regex_replace(ansible_collection_name ~ '.', '') }})
    )
    v["__common_github_api_headers"] = JSON::Any.new(
      %({{ {'GITHUB_TOKEN': lookup('ansible.builtin.env', 'GITHUB_TOKEN')} if (lookup('ansible.builtin.env', 'GITHUB_TOKEN')) else {} }})
    )
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    started = Time.instant
    result = renderer.render("{{ _common_dependencies }}")
    elapsed = Time.instant - started

    result.must_equal("python3-apt")
    expect(elapsed < 3.seconds).must_equal(true)
  end
end

# Round 170 (2026-08-23): found via buluma.bind's own vars/Debian.yml.
# `JinjaRenderer.rerender_nested_templates` used to JSON.parse-back
# EVERY re-rendered nested-template scalar, not just container-shaped
# (array/dict) results - so a purely numeric-looking role default like
# `bind_python_version: "{{ bind_default_python_version }}"` (where the
# referenced var is the quoted YAML STRING "3") silently became the
# INTEGER 3 here, diverging from real (non-jinja2_native) Ansible, which
# preserves the string type through any number of `{{ var }}`-only
# indirections. `bind_python_version == '3'` then compared Int64(3)
# against String("3") and came back false, picking the wrong branch of a
# `| ternary(...)` and installing the removed python2-era
# `python-netaddr`/`python-dnspython` package names on every real
# Debian/Ubuntu target instead of `python3-*`.
describe "JinjaRenderer.rerender_nested_templates (round 170 - scalar-vs-container parse-back)" do
  serial! # mutates process-global state (ENV / engine settings)

  it "keeps a purely-numeric-looking nested template as a string, not an int" do
    v = Hash(String, JSON::Any).new
    v["bind_default_python_version"] = JSON::Any.new("3")
    v["bind_python_version"] = JSON::Any.new("{{ bind_default_python_version }}")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ bind_python_version }}").must_equal("3")
    renderer.render("{{ 'True' if (bind_python_version == '3') else 'False' }}").must_equal("True")
  end

  it "still parses a container-shaped ('[...]') nested template back to a real array" do
    v = Hash(String, JSON::Any).new
    v["_docker_pip_packages"] = JSON.parse(%({"Debian": ["docker"]}))
    v["ansible_facts"] = JSON.parse(%({"os_family": "Debian"}))
    v["docker_pip_packages"] = JSON::Any.new("{{ _docker_pip_packages[ansible_facts['os_family']] }}")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ docker_pip_packages | length }}").must_equal("1")
  end

  it "recovers a real dict from a Python-repr (single-quoted) container a JSON reparse can't parse" do
    # Real bug found via a live confirm-phase round against jtyr.motd on
    # a real host: one of its motd_info__default list items is a BARE
    # `{{ {'Virtual': v} if cond else {'X': y} }}` conditional dict-
    # literal expression - the whole list item is a pure `{{ }}` value,
    # matching the container-shaped-reparse branch below, but Crinja's
    # own Finalizer stringifies a dict using single-quoted Python-repr
    # text ("{'Virtual': 'NO'}"), which JSON.parse correctly refuses to
    # parse (not valid JSON) - so it fell all the way back to a plain
    # STRING instead of a real dict, and a role's later
    # `{% for key, value in item %}` over that "dict" crashed with
    # "cannot unpack multiple values of type Crinja::Value". Fixed by
    # falling back to a genuine structural Crinja evaluation
    # (evaluate_value!) instead of giving up to a string when the JSON
    # reparse fails on container-shaped text.
    v = Hash(String, JSON::Any).new
    v["flag"] = JSON::Any.new(false)
    v["item"] = JSON::Any.new("{{ {'Virtual': 'NO'} if flag else {'Virtual': 'YES'} }}")

    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render("{% for key, value in item %}{{ key }}={{ value }}{% endfor %}").must_equal("Virtual=YES")
  end

  it "resolves .copy() on a dict, matching Python dict.copy()'s shallow copy" do
    # Found via a live confirm round against ipr-cnrs.nftables: its own
    # `nft_global_default_rules.copy()` (copy a default rule set before
    # customizing it per-table, a real role idiom) rendered
    # "... .copy is undefined" outright - fixed in the vendored crinja
    # fork itself (crystal-play-0.9.22), not a krikri-side patch - see
    # that fork's own PATCHES.md.
    v = Hash(String, JSON::Any).new
    v["base_rules"] = JSON.parse(%({"a": 1, "b": 2}))

    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render("{{ base_rules.copy() }}").must_equal("{'a': 1, 'b': 2}")
  end

  it "resolves .update(other) on a dict, matching Python dict.update()'s in-place merge" do
    # Same role as above (ipr-cnrs.nftables), a second, previously-masked
    # divergence found on real-host re-verify after the .copy() fix
    # landed: `globalmerged.update(nft_global_rules)` rendered
    # "globalmerged.update is undefined" outright - fixed in the vendored
    # crinja fork (crystal-play-0.9.23), not a krikri-side patch.
    v = Hash(String, JSON::Any).new
    v["base_rules"] = JSON.parse(%({"a": 1, "b": 2}))
    v["overrides"] = JSON.parse(%({"b": 99, "c": 3}))

    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer.render(
      "{% set merged = base_rules.copy() %}{% set _ = merged.update(overrides) %}{{ merged }}"
    ).must_equal("{'a': 1, 'b': 99, 'c': 3}")
  end

  it "exposes `environment` as a Jinja global mapped to the controller's OS env vars" do
    # Found via GROG.debug-variable's own `{{ environment | to_nice_json
    # }}` (a common "dump everything" debug template idiom) -
    # Ansible's Templar always exposes this global; krikri had no
    # concept of it at all and raised "'environment' is undefined".
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    ENV["KRIKRI_SPEC_ENV_PROBE"] = "probe-value"
    renderer.render("{{ environment.KRIKRI_SPEC_ENV_PROBE }}").must_equal("probe-value")
  ensure
    ENV.delete("KRIKRI_SPEC_ENV_PROBE")
  end

  it "keeps the newline after a `{%+ if ... +%}` tag (whitespace-control `+` modifier)" do
    # Regression: gzevd.docuum's docuum.service.j2 uses `{%+ if ... +%}`
    # around its optional service directives. A previous renderer
    # workaround pre-stripped the `+` markers (`{%+`/`+%}` -> `{%`/`%}`)
    # because Crinja 0.9.0 couldn't parse them; with trim_blocks on that
    # ate the newline the `+%}` was there to preserve, joining
    # `ExecStart=...` and `StandardOutput=syslog` onto ONE line - systemd
    # then fed "StandardOutput=syslog" to docuum as a CLI argument, the
    # service crash-looped, and the warm rerun's state=started failed.
    # The vendored Crinja fork now parses `+` natively, so the newline
    # must survive (Jinja2: `{%+ ... +%}` keeps the whitespace
    # trim_blocks/lstrip_blocks would otherwise strip on both sides).
    v = Hash(String, JSON::Any).new
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    rendered = renderer.render(
      "ExecStart=/usr/bin/docuum {%+ if true +%}\n" \
      "StandardOutput=syslog\n" \
      "{%+ endif +%}\n" \
      "Restart=on-failure"
    )

    rendered.must_equal("ExecStart=/usr/bin/docuum \nStandardOutput=syslog\n\nRestart=on-failure")
  end

  it "round-trips a whole-value '{{ boolean-expression }}' var as a real bool when another expression references it" do
    # Real bug found benchmarking galaxyproject.postfix (round 812025): its
    # own defaults/main.yml defines `__postfix_debian: "{{ ansible_os_family
    # == 'Debian' }}"` (and RedHat/SmartOS siblings), then a folded
    # `__postfix_packages: >-` nested ternary selects between the OS package
    # lists conditioned on those flags. A whole-single-span {{ }} value
    # renders to the TEXT "True"/"False", and render_pure_mustache_value
    # only re-typed container-shaped renders back natively - so every flag
    # reached Crinja's vars context as a non-empty (always-truthy) STRING
    # and the nested ternary picked the first (Debian) branch on every
    # host: krikri tried to `dnf install` bsd-mailx/amavisd-new on Rocky
    # where ansible-playbook's templar preserves the native boolean
    # and cleanly installs the RedHat list. Quoted-string repro guard:
    # buluma.bind's round-170 case above must keep its literal "3"/"True"
    # strings - only an exact unquoted True/False/None render is re-typed.
    v = Hash(String, JSON::Any).new
    v["ansible_os_family"] = JSON::Any.new("RedHat")
    v["__postfix_debian"] = JSON::Any.new("{{ ansible_os_family == 'Debian' }}")
    v["__postfix_redhat"] = JSON::Any.new("{{ ansible_os_family == 'RedHat' }}")
    v["__postfix_debian_packages"] = JSON.parse(%(["bsd-mailx", "amavisd-new"]))
    v["__postfix_redhat_packages"] = JSON.parse(%(["mailx", "postfix"]))
    v["__postfix_packages"] = JSON::Any.new(
      %({{ __postfix_debian_packages if __postfix_debian else (__postfix_redhat_packages if __postfix_redhat else None) }})
    )
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ __postfix_packages }}").must_equal("['mailx', 'postfix']")

    v["ansible_os_family"] = JSON::Any.new("Debian")
    renderer2 = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer2.render("{{ __postfix_packages }}").must_equal("['bsd-mailx', 'amavisd-new']")

    v["ansible_os_family"] = JSON::Any.new("Suse")
    renderer3 = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    renderer3.render("{{ __postfix_packages }}").must_equal("")
  end
end

describe "JinjaRenderer inline string-literal escapes (round 951xxx digit-escape)" do
  serial! # mutates process-global state (ENV / engine settings)

  # ansible-playbook 2.19.11 does NOT decode string-literal escapes
  # in inline `{{ }}` task-arg templating: its own AnsibleLexer doubles
  # every backslash before Jinja's `unicode-escape` decode, netting exact
  # passthrough. The vendored Crinja fork (crystal-play-0.9.58) implements
  # that via `Config#verbatim_expression_strings` - set on this shared
  # environment - replacing the old preserve_inline_string_escapes
  # re-encoding workaround at ExpressionEvaluator's leading-paren call
  # site. All expectations below match live real-ansible-playbook runs.
  private def renderer
    Krikri::VariableSubstitutor::JinjaRenderer.new(Hash(String, JSON::Any).new)
  end

  it "renders a digit escape as a literal backslash, not an octal control character" do
    # Used to render V<0x01>-<0x02>: `\1` was read as an octal escape.
    renderer.render(%q({{ 'V\1-\2' }})).must_equal(%q(V\1-\2))
    renderer.render(%q({{ 'V\1-\2' | length }})).must_equal("6")
  end

  it "keeps a regex_replace backreference argument working" do
    # The replacement arg arrives as the literal characters `\1`, which is
    # what makes it a backreference for Ansible's regex engine
    # (Ansible renders fooX-123-Xbar; the octal corruption used to
    # produce fooX-<0x01>-Xbar and no substitution).
    renderer.render(%q({{ 'foo123bar' | regex_replace('(\d+)', 'X-\1-X') }})).must_equal("fooX-123-Xbar")
  end

  it "keeps the common escapes verbatim too (\\n \\t \\\\ \\' \\\" stay backslash text)" do
    renderer.render(%q({{ 'a\nb' | length }})).must_equal("4")
    renderer.render(%q({{ 'a\tb' }})).must_equal(%q(a\tb))
    renderer.render(%q({{ 'a\\b' | length }})).must_equal("4")
    renderer.render(%q({{ "a\'b" }})).must_equal(%q(a\'b))
    renderer.render(%q({{ 'a\"b' }})).must_equal(%q(a\"b))
    # b64 of the literal 8 characters `3.12.1\n`, not of a real newline.
    renderer.render(%q({{ '3.12.1\n' | b64encode }})).must_equal("My4xMi4xXG4=")
  end

  it "still DECODES escapes inside {% %} statement literals (inline and .j2 files decode; only {{ }} passes through)" do
    # Ansible renders exactly `3-4` for this: the statement decoded,
    # the expression did not.
    renderer.render(%q({% set z = 'a\nb' %}{{ z | length }}-{{ 'a\nb' | length }})).must_equal("3-4")
    renderer.render(%q({% if 'a\tb' | length == 3 %}LEN3{% endif %})).must_equal("LEN3")
  end
end

describe "out-of-range subscript strictness (differential-fuzz fix, krikri-jinja v0.4.22)" do
  serial! # mutates process-global state (ENV / engine settings)

  # The hand-rolled evaluator always hard-failed an out-of-range list
  # index like Ansible ("object of type 'list' has no attribute 9"),
  # but the delegation path (JinjaRenderer#evaluate_value!) rendered the
  # lenient "undefined" sentinel because the engine mapped a failed
  # subscript to its lenient chainable undefined. The engine now produces
  # a STRICT undefined with Jinja2 3.1.6's own message for an
  # out-of-range list/tuple index, an integer subscript of a None base,
  # any chain off those failures, and a subscript into a lazy generator
  # result - so BOTH entry points fail the task, while `| default(...)`
  # still catches the failure the way Ansible answers it.
  it "raises on an out-of-range list index through evaluate_value!" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(
      {"list_ints" => JSON.parse(%([3, 1, 2]))} of String => JSON::Any)
    assert_raises_message(KrikriJinja::TemplateError, "list object has no element 9") do
      renderer.evaluate_value!("list_ints[9]")
    end
  end

  it "raises on an integer subscript of a None base through evaluate_value!" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(
      {"none_var" => JSON::Any.new(nil)} of String => JSON::Any)
    assert_raises_message(KrikriJinja::TemplateError, "None has no element 0") do
      renderer.evaluate_value!("none_var[0]")
    end
  end

  it "still lets default() consume an out-of-range index" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(
      {"list_ints" => JSON.parse(%([3, 1, 2]))} of String => JSON::Any)
    renderer.evaluate_value!("list_ints[9] | default('x')").must_equal(JSON::Any.new("x"))
  end

  it "keeps an in-range negative index and a lenient dict-key miss working" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(
      {"list_ints" => JSON.parse(%([3, 1, 2])), "dict_simple" => JSON.parse(%({"a": 1}))} of String => JSON::Any)
    renderer.evaluate_value!("list_ints[-1]").must_equal(JSON::Any.new(2_i64))
    renderer.evaluate_value!("dict_simple['missing']").must_be_nil
  end
end

describe "lazy generator stringification (differential-fuzz follow-up, krikri-jinja v0.4.23)" do
  serial! # mutates process-global state (ENV / engine settings)

  # ansible-core 2.19 materializes a lazy filter generator into a
  # real list before stringification - `{{ l | unique ~ 'x' }}` renders
  # "['b', 'a']x" (live-verified), not the leaked
  # #<KrikriJinja::GeneratorValue:0x...> repr both krikri evaluators used
  # to agree on.
  it "renders a `~`-concatenated generator result as a real list" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(
      {"list_strs" => JSON.parse(%(["b", "a", "b"]))} of String => JSON::Any)
    renderer.render("{{ list_strs | unique ~ 'x' }}").must_equal("['b', 'a']x")
  end

  it "renders a bare generator result as a real list" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(
      {"list_strs" => JSON.parse(%(["b", "a", "b"]))} of String => JSON::Any)
    renderer.render("{{ list_strs | unique }}").must_equal("['b', 'a']")
  end
end

# ansible-core 2.19 materializes the iterator/generator result of every
# filter invocation at the call boundary (`_wrap_plugin_output`), so a
# `select`/`map`/`reject` generator reaches the next operation as a real
# list. Found via xolyu.mariadb's dynamic.cnf.j2:
# `{% set present_keys = option_keys | select('match', ...) %}` then
# `present_keys | length` and `ns.handled_options + present_keys` both
# failed with "object of type KrikriJinja::GeneratorValue has no length" /
# "unsupported operands for +" while real Ansible rendered the template
# (all expectations below live-verified against ansible-core 2.19.11).
describe "filter call boundaries materialize lazy generators (xolyu.mariadb)" do
  it "takes the length of a select() generator" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(
      {"list_strs" => JSON.parse(%(["a", "b", "c"]))} of String => JSON::Any)
    renderer.evaluate_value!("list_strs | select('match', '^[ab]$') | length").must_equal(JSON::Any.new(2_i64))
  end

  it "takes the length of a reject() generator" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(
      {"list_strs" => JSON.parse(%(["a", "b", "c"]))} of String => JSON::Any)
    renderer.evaluate_value!("list_strs | reject('match', '^[ab]$') | length").must_equal(JSON::Any.new(1_i64))
  end

  it "adds a select() generator to a plain list" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(
      {"list_strs" => JSON.parse(%(["a", "b", "c"])), "handled" => JSON.parse(%(["z"]))} of String => JSON::Any)
    renderer.evaluate_value!("handled + (list_strs | select('match', '^[ab]$'))").must_equal(JSON.parse(%(["z", "a", "b"])))
  end

  it "takes the length of a map() generator" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(
      {"list_strs" => JSON.parse(%(["a", "b", "c"]))} of String => JSON::Any)
    renderer.evaluate_value!("list_strs | map('upper') | length").must_equal(JSON::Any.new(3_i64))
  end

  it "still raises a deferred generator error, now at the consuming boundary" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(
      {"list_strs" => JSON.parse(%(["a", "b", "c"]))} of String => JSON::Any)
    assert_raises(KrikriJinja::TemplateError) do
      renderer.evaluate_value!("list_strs | slice(0) | length")
    end
  end
end

# Rounds 5300003 (wasilak.centos-hashiui) / 5300004
# (SathiyarajPeriyannan.vsphere): a role default whose value is itself a
# template referencing a name set nowhere (`server_ip: "{{ bind_addr }}"`)
# used to survive the template action plugin's defer-walk as raw
# `{{ bind_addr }}` text and a .j2 that read it rendered that text
# verbatim into the file (rc=0) where ansible-playbook 2.19.11 fails the
# task with the chain's innermost message ('bind_addr' is undefined).
# The collector walk (defer_unresolved + deferred_leaves) now marks those
# leaves; TemplateActionPlugin's engine-scope load turns the marker into
# a strict Undefined.
describe "JinjaRenderer.rerender_nested_templates chain-undefined leaf marking (rounds 5300003/5300004)" do
  it "marks a leaf that bottoms out at a name set nowhere with the innermost message" do
    vars = {"server_ip" => JSON::Any.new("{{ bind_addr }}")}
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    leaves = {} of String => String

    result = Krikri::VariableSubstitutor::JinjaRenderer.rerender_nested_templates(
      JSON::Any.new("{{ bind_addr }}"), sub, defer_unresolved: true, deferred_leaves: leaves
    )

    message = Krikri.undefined_leaf_message?(result.as_s)
    message.must_equal("'bind_addr' is undefined")
    # The collection record keys the leaf's RAW text (kept for future
    # introspection; the marker itself is what the engine scope sees).
    leaves["{{ bind_addr }}"].must_equal("'bind_addr' is undefined")
  end

  it "marks the innermost name through a multi-level chain" do
    vars = {
      "outer"  => JSON::Any.new("{{ middle }}"),
      "middle" => JSON::Any.new("{{ deepest }}"),
    }
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    leaves = {} of String => String

    result = Krikri::VariableSubstitutor::JinjaRenderer.rerender_nested_templates(
      JSON::Any.new("{{ outer }}"), sub, defer_unresolved: true, deferred_leaves: leaves
    )

    Krikri.undefined_leaf_message?(result.as_s).must_equal("'deepest' is undefined")
  end

  it "keeps a defined chain rendering through the collector unchanged" do
    vars = {
      "outer" => JSON::Any.new("{{ inner }}"),
      "inner" => JSON::Any.new("realvalue"),
    }
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    leaves = {} of String => String

    result = Krikri::VariableSubstitutor::JinjaRenderer.rerender_nested_templates(
      JSON::Any.new("{{ outer }}"), sub, defer_unresolved: true, deferred_leaves: leaves
    )

    result.as_s.must_equal("realvalue")
    leaves.must_equal({} of String => String)
  end

  it "keeps a defined nested container rendering through the collector unchanged" do
    # The rounds-530000x worry, container side: a dict leaf whose value is
    # a resolvable chain must still come out as the rendered value (not
    # marked) so existing template rendering of container role defaults
    # is untouched by the marking.
    vars = {
      "config"    => JSON.parse(%({"addr": "{{ bind_addr }}"})),
      "bind_addr" => JSON::Any.new("10.0.0.1"),
    }
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    leaves = {} of String => String

    result = Krikri::VariableSubstitutor::JinjaRenderer.rerender_nested_templates(
      vars["config"], sub, defer_unresolved: true, deferred_leaves: leaves
    )

    result.as_h["addr"].as_s.must_equal("10.0.0.1")
  end

  it "keeps the collector-less defer walk raw (round-952484 filter-chain laziness unchanged)" do
    # defer_unresolved WITHOUT a collector is every other path's shape
    # (FilterEngine/ConditionalEvaluator lazy sibling leaves): those still
    # return the untouched raw text - only the template action plugin's
    # collecting walk marks.
    vars = {"server_ip" => JSON::Any.new("{{ bind_addr }}")}
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")

    result = Krikri::VariableSubstitutor::JinjaRenderer.rerender_nested_templates(
      JSON::Any.new("{{ bind_addr }}"), sub, defer_unresolved: true
    )

    result.as_s.must_equal("{{ bind_addr }}")
  end

  it "renders a zero-output-node block-only value to nil and {{ '' }} to \"\" (issue 388)" do
    # Real ansible (GitHub issue #388, confirmed vs upstream) renders a
    # template whose output node list is EMPTY - block tags only, no
    # literal text, no `{{ }}` spans - by natively concatenating zero
    # nodes, which is None, not "": `{% if nope is defined %}x{% endif %}`
    # yields None. A whole-string single span (`{{ '' }}`) is ONE empty
    # node instead, so it keeps the string "".
    sub = Krikri::VarSubstitutor.new(vars: {} of String => JSON::Any, host_name: "h1")

    Krikri::VariableSubstitutor::JinjaRenderer.rerender_nested_templates(
      JSON::Any.new("{% if nope is defined %}x{% endif %}"), sub
    ).raw.must_equal(nil)

    Krikri::VariableSubstitutor::JinjaRenderer.rerender_nested_templates(
      JSON::Any.new("{{ '' }}"), sub
    ).as_s.must_equal("")
  end

  it "keeps the trailing newline trim_blocks eats after a folded scalar's bare block tag (issue 287)" do
    # The folded `shell: >` shape from issue 287: folding joins the
    # source lines into ONE line, so the scalar's only newline is its
    # own terminator, and trim_blocks eats it right after `{% endif %}`.
    # Ansible's do_template counts the source's trailing newlines
    # against the rendered result's and appends the deficit
    # (live-verified: `cmd == "echo /tmp/x.phar \n"`), so the newline is
    # part of the rendered command even when the if-branch is off.
    v = {"p" => JSON::Any.new("/tmp/x.phar")}
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    template = %(echo {{ p }} {% if (zzz is defined) %} --bin-dir={{ zzz }} {% endif %}\n)
    renderer.render(template).must_equal("echo /tmp/x.phar \n")
  end

  it "appends the deficit when a block tag ends the source past a defined body" do
    # Same count-vs-count convention, body-lives branch: without the
    # append the source's final newline (after `{% endif %}`) is gone
    # and the result ends mid-word with `x`.
    v = {"p" => JSON::Any.new("1"), "q" => JSON::Any.new(true)}
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("echo {{ p }}\n{% if q %}x{% endif %}\n").must_equal("echo 1\nx\n")
  end

  it "renders a key access past an untouched undefined sibling leaf (issue #422)" do
    # ansibleguy.linux_bootstrap's own defaults shape, live-verified vs
    # 2.19.11: the role computes `BOOTSTRAP` by combine-ing a defaults
    # dict that carries an UNTOUCHED sibling leaf `ssh.port:
    # "{{ ansible_port }}"` bottoming out at a name set nowhere (the
    # role expects the caller to pass -e ansible_port=22, which the
    # bare role test doesn't). Ansible templates a container variable's
    # values per-access even under STRICT module-arg finalization, so
    # the hostname task
    # `{{ BOOTSTRAP.hostname | default(inventory_hostname) }}` renders
    # the default, while krikri's eager whole-container scope walk
    # failed it with the sibling's 'ansible_port' is undefined (rc 2,
    # 8 blocks vs 37). The strict flag is what module-arg finalization
    # passes; the sibling must survive untouched.
    vars = {
      "defaults_bo"        => JSON.parse(%({"configure_users": true, "ssh": {"port": "{{ ansible_port }}"}})),
      "bootstrap"          => JSON.parse(%({})),
      "BOOTSTRAP"          => JSON::Any.new("{{ defaults_bo | combine(booty | default(bootstrap), recursive=true) }}"),
      "inventory_hostname" => JSON::Any.new("testhost"),
    }
    sub = Krikri::VarSubstitutor.new(vars: vars)

    sub.substitute(%({{ BOOTSTRAP.hostname | default(inventory_hostname) }}), strict: true)
      .must_equal("testhost")
  end

  it "still fails a strict read of the undefined sibling leaf itself (issue #422)" do
    # The other half of the laziness matrix: the SAME leaf, actually
    # ACCESSED under strict finalization, still hard-fails with the
    # innermost missing name - fail-on-access, not fail-on-prepare.
    vars = {
      "defaults_bo" => JSON.parse(%({"configure_users": true, "ssh": {"port": "{{ ansible_port }}"}})),
      "bootstrap"   => JSON.parse(%({})),
      "BOOTSTRAP"   => JSON::Any.new("{{ defaults_bo | combine(booty | default(bootstrap), recursive=true) }}"),
    }
    sub = Krikri::VarSubstitutor.new(vars: vars)

    assert_raises_message(Krikri::UndefinedVariableError, /'ansible_port' is undefined/) do
      sub.substitute(%({{ BOOTSTRAP.ssh.port }}), strict: true)
    end
  end

  it "renders a block-tag task arg whose is-defined guard reaches only into a sibling key (issue #422)" do
    # The second live ansibleguy.linux_bootstrap failure, the
    # `Set localhost name resolution` lineinfile `line:` arg: a value
    # with `{% if BOOTSTRAP.hostname is defined %}` guards. Resolving
    # BOOTSTRAP for the guard runs it through the unresolvable_template?
    # verdict probe, and the probe's own final strict render re-scanned
    # the container scope preparation had just DEFERRED - raising on the
    # untouched `ssh.port` sibling and demoting the whole BOOTSTRAP to
    # undefined, so the strict render died with "'BOOTSTRAP' is
    # undefined" where ansible-core (live-verified vs 2.19.11) simply
    # answers the is-defined question False and renders the line.
    vars = {
      "defaults_bo"        => JSON.parse(%({"ssh": {"port": "{{ ansible_port }}"}})),
      "bootstrap"          => JSON.parse(%({})),
      "BOOTSTRAP"          => JSON::Any.new("{{ defaults_bo | combine(booty | default(bootstrap), recursive=true) }}"),
      "inventory_hostname" => JSON::Any.new("testhost"),
    }
    sub = Krikri::VarSubstitutor.new(vars: vars)

    # The verdict probe itself: asking whether BOOTSTRAP bottoms out
    # must not answer "yes" because of a leaf the guard never reaches.
    sub.unresolvable_template?(%({{ defaults_bo | combine(booty | default(bootstrap), recursive=true) }})).must_equal(false)

    rendered = sub.substitute(
      "127.0.1.1 {{ inventory_hostname }}\n{% if BOOTSTRAP.hostname is defined %}{{ BOOTSTRAP.hostname }}{% endif %}",
      strict: true
    )
    rendered.must_include("127.0.1.1 testhost")
    rendered.wont_include("{{")
    rendered.wont_include("undefined")
  end

  it "fails a strict span whose container result still carries a deferred member" do
    # A whole container task arg or set_fact reads every member, so a
    # quoted `"{{ postgresql_version }}"` in the serialized list is not
    # untouched lazy content - real ansible fails the task (issue #3058).
    vars = {
      "postgresql_packages" => JSON.parse(%(["postgresql-{{ postgresql_version }}", "postgresql-contrib"])),
    }
    sub = Krikri::VarSubstitutor.new(vars: vars)

    assert_raises_message(Krikri::UndefinedVariableError, /'postgresql_version' is undefined/) do
      sub.substitute(%({{ postgresql_packages | list }}), strict: true)
    end
  end

  it "treats a deferred container member as undefined for is defined and default (issue #3075)" do
    # Live-verified vs ansible-core 2.21.6: a member whose own template
    # bottoms out at an unset name answers `is defined` False and lets
    # default() rescue it, while a consuming read still reports the leaf's
    # innermost missing name.
    vars = {
      "d" => JSON.parse(%({"RedHat": "{{ missing_a }}/x"})),
    }
    sub = Krikri::VarSubstitutor.new(vars: vars)

    sub.substitute(%(defined={{ d['RedHat'] is defined }}), strict: true).must_equal("defined=False")
    sub.substitute(%(default={{ d['RedHat'] | default('D') }}), strict: true).must_equal("default=D")
    assert_raises_message(Krikri::UndefinedVariableError, /'missing_a' is undefined/) do
      sub.substitute(%({{ d['RedHat'] }}), strict: true)
    end
  end

  it "marks a chained default over deferred container members unresolvable (issue #3075)" do
    # The role-shaped checkmk_agent_url chain: every lookup is either a
    # missing key or the deferred RedHat member, so the whole stored value
    # bottoms out at checkmk_site_url and must answer `is defined` False.
    vars = {
      "ansible_distribution"               => JSON::Any.new("Rocky"),
      "ansible_os_family"                  => JSON::Any.new("RedHat"),
      "ansible_distribution_major_version" => JSON::Any.new("9"),
      "_checkmk_agent_url"                 => JSON.parse(%({"RedHat": "{{ checkmk_site_url }}/x.rpm"})),
      "checkmk_agent_url"                  => JSON::Any.new("{{ _checkmk_agent_url[ansible_distribution ~ '_' ~ ansible_distribution_major_version]|default(_checkmk_agent_url[ansible_os_family])|default(_checkmk_agent_url['default']) }}"),
    }
    sub = Krikri::VarSubstitutor.new(vars: vars)

    sub.unresolvable_template?(vars["checkmk_agent_url"].as_s).must_equal(true)
    Krikri::ConditionalEvaluator.evaluate("checkmk_agent_url is defined", vars).must_equal(false)
  end

  it "fails a strict whole-dict read with a deferred member, as ansible does" do
    # The same read through a dict container: `{{ d }}` finalizes every
    # value, so the deferred member's missing name fails the span even
    # though the sibling key is rendered.
    vars = {
      "d" => JSON.parse(%({"a": 1, "b": "{{ nope }}"})),
    }
    sub = Krikri::VarSubstitutor.new(vars: vars)

    assert_raises_message(Krikri::UndefinedVariableError, /'nope' is undefined/) do
      sub.substitute(%({{ d }}), strict: true)
    end
  end
end

describe "unknown filter wording by Jinja compiler frame (issue #2293)" do
  serial! # mutates process-global state (ENV / engine settings)

  # Real ansible-core 2.21.6 words an unresolvable filter name by the frame
  # it sits in: an if condition or a conditional expression is a SOFT frame,
  # which Jinja only resolves when that frame runs, so the render itself
  # fails with "Error rendering template: No filter named 'x' found."; every
  # other construct resolves the name while compiling the template and fails
  # with "Syntax error in template: No filter named 'x'." (live-verified vs
  # 2.21.6, ChristopherDavenport.openssl's `{% if __openssl_version|failed
  # %}false{% else %}true{% endif %}` set_fact value).
  it "words a soft-frame filter name as a render failure on both render paths" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    template = "{% if 1|no_such_filter %}yes{% else %}no{% endif %}"

    assert_raises_message(Krikri::VariableSubstitutor::TemplateRenderError,
      "Error rendering template: No filter named 'no_such_filter' found.") do
      renderer.render(template)
    end
    assert_raises_message(Krikri::VariableSubstitutor::TemplateRenderError,
      "Error rendering template: No filter named 'no_such_filter' found.") do
      renderer.render_capturing_chunks!(template)
    end
  end

  it "keeps the compile-time wording for a name outside a soft frame" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    template = "{% for i in [1] %}{{ i|no_such_filter }}{% endfor %}"

    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError,
      "No filter named 'no_such_filter'.") do
      renderer.render(template)
    end
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError,
      "No filter named 'no_such_filter'.") do
      renderer.render_capturing_chunks!(template)
    end
  end
end
