require "../minitest_helper"

# ansible-core 2.21.6's native typing rule (live-verified against
# ansible-playbook 2.21.6; originally captured on 2.19.11): a template whose whole AST is one output node
# (`{{ expr }}`) returns the NATIVE type of the expression - a Jinja string
# expression stays a str even when its text looks like a number ("{{ '8.9' }}"
# is the string "8.9", never the float 8.9); only an expression that actually
# evaluates to a number/bool ("{{ 8.9 }}", "{{ '42' | int }}", a var whose
# value is already one) is numeric. Multi-span/literal-text templates
# ("v{{ x }}") are always str. krikri's set_fact path used to re-coerce the
# substituted STRING by shape - pre-2.19 ANSIBLE_JINJA2_NATIVE=off
# literal_eval behavior, present since the plugin was introduced (0.9.24) -
# so "{{ '8.9' }}" became the float 8.9 and "{{ 'true' }}" the bool true.
# Found via pluggero.openssh (round 981024): its
# `openssh_installed_version != openssh_pkg_mgr_version` guard compared a
# coerced float against the real string, was always true, and reinstalled
# openssh on every run. The fix threads the expression's structurally
# evaluated type across the strings-only param wire (NATIVE_TYPED_PREFIX +
# JSON) and the set_fact plugin decodes it instead of re-coercing.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(yaml : String)
  playbook = File.tempname("set-fact-native", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "set_fact keeps a Jinja string expression a string (2.21 native typing)" do
  it "matches Ansible's type_debug for the full string-vs-native matrix" do
    # Every line below is live-verified against ansible-playbook
    # 2.21.6 with the identical playbook (str/str/str/str/str/float/int/
    # int/float/str/str/str/str, all comparisons True).
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - set_fact:
              a: "{{ '8.9' }}"
              b: "{{ 'x8.9' | regex_replace('x', '') }}"
              c: "{{ '0644' }}"
              d: "{{ '1e3' }}"
              e: "{{ 'true' }}"
              f: "{{ 8.9 }}"
              g: "{{ 42 }}"
              h: "{{ '42' | int }}"
              i: "{{ '8.9' | float }}"
          - set_fact:
              x: 5
          - set_fact:
              j: "{{ x ~ '' }}"
              k: "v{{ 5 }}"
          - command: echo 8.9
            register: r
          - set_fact:
              l: "{{ r.stdout }}"
              m: "{{ '8.9' | regex_search('8.9') }}"
          - debug:
              msg: "A={{ a | type_debug }} B={{ b | type_debug }} C={{ c | type_debug }} D={{ d | type_debug }} E={{ e | type_debug }} F={{ f | type_debug }} G={{ g | type_debug }} H={{ h | type_debug }} I={{ i | type_debug }} J={{ j | type_debug }} K={{ k | type_debug }} L={{ l | type_debug }} M={{ m | type_debug }} EQA={{ a == '8.9' }} EQB={{ b == '8.9' }}"
      YAML

    status.success?.must_equal(true)
    output.must_include("A=str")
    output.must_include("B=str")
    output.must_include("C=str")
    output.must_include("D=str")
    output.must_include("E=str")
    output.must_include("F=float")
    output.must_include("G=int")
    output.must_include("H=int")
    output.must_include("I=float")
    output.must_include("J=str")
    output.must_include("K=str")
    output.must_include("L=str")
    output.must_include("M=str")
    output.must_include("EQA=True")
    output.must_include("EQB=True")
  end

  it "keeps a numeric-looking string fact string across a second set_fact hop" do
    # The openssh shape itself: the string fact re-referenced from another
    # whole-span template must not pick a numeric type back up downstream.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - set_fact:
              ver: "{{ '8.9' }}"
          - set_fact:
              ver2: "{{ ver }}"
          - debug:
              msg: "T={{ ver2 | type_debug }} EQ={{ ver2 == '8.9' }} NE={{ ver2 != '8.9' }}"
      YAML

    status.success?.must_equal(true)
    output.must_include("T=str")
    output.must_include("EQ=True")
    output.must_include("NE=False")
  end

  it "still native-types expressions that genuinely evaluate to numbers/bools/containers" do
    # The legitimate native-typing cases the wire fix must not regress:
    # {{ 5 }} -> int, {{ true }} -> bool, a pre-typed int var hop stays
    # int, a container expression stays a real list/dict.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - set_fact:
              n: 5
          - set_fact:
              i: "{{ 5 }}"
              bo: "{{ true }}"
              hop: "{{ n }}"
              lst: "{{ [1, 2] }}"
              dct: "{{ {'a': 1} }}"
          - debug:
              msg: "I={{ i | type_debug }} BO={{ bo | type_debug }} HOP={{ hop | type_debug }} LST={{ lst | type_debug }} DCT={{ dct | type_debug }} SUM={{ i + 1 }}"
      YAML

    status.success?.must_equal(true)
    output.must_include("I=int")
    output.must_include("BO=bool")
    output.must_include("HOP=int")
    output.must_include("LST=list")
    output.must_include("DCT=dict")
    output.must_include("SUM=6")
  end

  it "keeps a whole-span dict leaf native next to a mixed-text list item" do
    # calvinbui.ansible_sonarr_docker shape: `volumes: ["{{ cfg }}:/config"]`
    # beside `env: "{{ envv }}"` in one set_fact dict. Ansible keeps env a
    # dict; krikri used to stringify it into Python-repr text.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          envv: {PUID: "1000"}
          cfg: /tmp/cfg
        tasks:
          - set_fact:
              params:
                volumes:
                  - "{{ cfg }}:/config"
                env: "{{ envv }}"
          - debug:
              msg: "E={{ params.env | type_debug }} V={{ params.volumes[0] }}"
      YAML

    status.success?.must_equal(true)
    output.must_include("E=dict")
    output.must_include("V=/tmp/cfg:/config")
  end

  it "keeps a quoted module mode string a string (mode: \"{{ '0644' }}\")" do
    # Module params string-coerce through their own argspec, so a quoted
    # "0644" must reach the module as the string "0644" (octal digits),
    # never the decimal int 420.
    path = PluginSpecHelper.tmp_path("krikri-native-mode")
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - file:
              path: #{path}
              state: touch
              mode: "{{ '0644' }}"
          - command: stat -c %a #{path}
            register: m
          - debug:
              msg: "MODE={{ m.stdout }}"
      YAML

    status.success?.must_equal(true)
    output.must_include("MODE=644")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "evaluates a whole-span expression exactly once (side-effecting lookups)" do
    # The native-type recovery must REPLACE the string substitution, not
    # run in addition to it: evaluating twice ran a pipe lookup twice and
    # stored the second run's output ("2"). ansible-playbook 2.21.6
    # runs it once and stores the string "1" (live-verified).
    counter = File.tempname("set-fact-once", ".txt")
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - set_fact:
              x: "{{ lookup('pipe', 'echo run >> #{counter}; wc -l < #{counter}') }}"
          - debug:
              msg: "X={{ x }} T={{ x | type_debug }}"
      YAML

    status.success?.must_equal(true)
    output.must_include("X=1 T=str")
    File.read(counter).lines.size.must_equal(1)
  ensure
    File.delete(counter) if counter && File.exists?(counter)
  end

  it "keeps a dict-valued set_fact's bool leaf native (xolyu.mariadb round-1300026)" do
    # The role's "Define mariadb_version." set_fact maps template leaves
    # over the mysql --version output. ansible-core templates each
    # mapping value natively, so the `is not none` leaf lands in the
    # fact as a real bool; the flat string substitution produced the
    # text "True" (live-verified vs ansible-playbook 2.21.6: both
    # engines then print M=bool V=str).
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          item: "mysql  Ver 15.1 Distrib 10.6.7-MariaDB, for Linux (x86_64) using readline 5.1"
        tasks:
          - set_fact:
              mariadb_version:
                is_mariadb: "{{ item | regex_search('MariaDB') is not none }}"
                version: '{{ item | regex_findall(''(\\d+\\.\\d+\\.\\d+)-MariaDB'') | first | default("") }}'
                major: '{{ ( item | regex_findall(_regex_ver_components) ).0.0 | default("") }}'
            vars:
              _regex_ver_components: '(\\d+)\\.(\\d+)\\.(\\d+)-MariaDB'
          - debug:
              msg: "M={{ mariadb_version.is_mariadb | type_debug }} V={{ mariadb_version.version | type_debug }} J={{ mariadb_version.major | type_debug }}"
      YAML

    status.success?.must_equal(true)
    output.must_include("M=bool")
    output.must_include("V=str")
    output.must_include("J=str")
  end

  it "keeps block-tag yes/no output a string so when: fails the bool check" do
    # Issue #469: ansible-core keeps `{% if %}...{% endif %}` output a
    # str (native typing needs the whole AST to be one expression), so
    # `when: a` on a fact holding the text "yes" errors with the
    # conditional-type message instead of silently coercing to true.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - set_fact:
              a: '{% if true %}yes{% else %}no{% endif %}'
          - debug:
              msg: never runs
            when: a
      YAML

    status.success?.must_equal(false)
    output.must_include("Conditionals must have a boolean result")
  end

  it "keeps block-tag True/False output a string so when: fails the bool check" do
    # Issue #469 (criecm.common's do_sys): the exact text "True" is also
    # a str in ansible when it comes from block-tag output, so the strict
    # conditional gate must not mistake it for a preserved bool.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - set_fact:
              do_sys: "{% if true %}True{% else %}False{% endif %}"
          - debug:
              msg: never runs
            when: do_sys
      YAML

    status.success?.must_equal(false)
    output.must_include("Conditionals must have a boolean result")
    output.wont_include("\"msg\": \"never runs\"")
  end

  it "still runs when: on a real bool fact" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - set_fact:
              literal_bool: true
              expr_bool: "{{ 1 == 1 }}"
          - debug:
              msg: literal ran
            when: literal_bool
          - debug:
              msg: expr ran
            when: expr_bool
          - set_fact:
              from_item: "{{ item }}"
            loop: ["{{ 1 == 1 }}"]
          - debug:
              msg: item ran
            when: from_item
      YAML

    status.success?.must_equal(true)
    output.must_include("literal ran")
    output.must_include("expr ran")
    # a templated loop item is natively typed in ansible, not "True" text
    output.must_include("item ran")
  end

  it "types a block-tag set_fact by its runtime output chunks (issue #1686)" do
    # ansible-core 2.19+ native typing decided by RUNTIME output chunks,
    # not the rendered text's shape (live-verified vs 2.21.5, the exact
    # matrix below): exactly one non-stringified `{{ }}` chunk keeps its
    # native type - the `{% set %}` list IS the list (and is then usable
    # as a loop: source), a comment adds no chunk, a single-iteration for
    # keeps the item's type - while two chunks join into the str "12" and
    # a literal-text chunk stays the str "5". krikri used to re-type the
    # rendered TEXT by shape: the list stayed a repr string (breaking the
    # loop) and "12" became the int 12.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - set_fact:
              a: "{% set n = 5 %}{{ n }}"
              b: "{% set l = ['a','b'] %}{{ l }}"
              e: "{% if true %}{{ 5 }}{% endif %}"
              f: "{% for i in [1,2] %}{{ i }}{% endfor %}"
              g: "{% for i in [1] %}{{ i }}{% endfor %}"
              h: "{% if true %}5{% endif %}"
              i2: "{# c #}{{ 5 }}"
              j2: "{% set s = '5' %}{{ s }}"
              k2: "{% set d = {'a': 1} %}{{ d }}"
              l2: "{% if false %}{{ 5 }}{% endif %}"
              o2: "{% set t = true %}{{ t }}"
          - debug:
              msg: "A={{ a | type_debug }} B={{ b | type_debug }} E={{ e | type_debug }} F={{ f | type_debug }} G={{ g | type_debug }} H={{ h | type_debug }} I={{ i2 | type_debug }} J={{ j2 | type_debug }} K={{ k2 | type_debug }} L={{ l2 | type_debug }} O={{ o2 | type_debug }} FV={{ f }}"
          - debug: msg="loop-test {{ item }}"
            loop: "{{ b }}"
      YAML

    status.success?.must_equal(true)
    output.must_include("A=int B=list E=int F=str G=int H=str I=int J=str K=dict L=NoneType O=bool FV=12")
    output.must_include("loop-test a")
    output.must_include("loop-test b")
  end

  it "keeps a block-tag render with literal text beside its chunk a string (issue #2300)" do
    # ansible's native_concat keeps an output node's type only for a
    # genuinely one-node render: a single literal text node beside it joins
    # everything into a plain str, whatever the chunk's type (live-verified
    # vs 2.21.6, the matrix below). sorrowless.tls builds its
    # `list_delete_subdirectories` fact from a folded `>` scalar mixing one
    # list chunk with literal " + " text; krikri kept the list, so the
    # role's `with_items:` file loop skipped instead of running once with
    # the string as its item.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          tls:
            acme_domains: []
        tasks:
          - set_fact:
              lit: "{{ [] }} + {% if tls.acme_domains %}x{% else %}[]{% endif %}"
              prefix: "{% if true %}x{% endif %}{{ [] }}"
              suffix: "{{ [] }} {% if false %}x{% endif %}"
              alone: "{% if true %}{{ [] }}{% endif %}"
              nl: >
                {% if true %}{{ [1] }}{% endif %}
          - debug:
              msg: "LIT={{ lit | type_debug }} PRE={{ prefix | type_debug }} SUF={{ suffix | type_debug }} ALONE={{ alone | type_debug }} NL={{ nl | type_debug }} V=[{{ lit }}] LEN={{ lit | length }}"
      YAML

    status.success?.must_equal(true)
    output.must_include("LIT=str PRE=str SUF=str ALONE=list NL=list V=[[] + []] LEN=7")
  end

  it "native-types a multi-line block-scalar span, trailing newline and all (issue #2317)" do
    # Jinja's lexer drops exactly ONE trailing newline sequence from the
    # template source before parsing (keep_trailing_newline defaults to
    # false and ansible-core never turns it on), so a `|` block scalar -
    # the idiomatic way a role writes a multi-line `{{ }}` - is still one
    # output node and keeps the expression's own type. gwerlas.system
    # fills `system_packages: |` that way and hands it to
    # `apt: name: "{{ system_packages }}"`; this engine kept the fact the
    # joined STRING `"['acl', 'apparmor', ...]"`, so apt took `['acl'` as
    # a glob name and failed the whole run with "No package(s) matching
    # '['acl'' available" where real installed every package.
    # Live-verified vs ansible-playbook 2.21.6: MULTI/ONE/TWO/CRLF are
    # list/list/str/list, and a trailing SPACE or a LEADING newline is the
    # second TemplateData node that keeps the value a str.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          x: ["a", "b"]
        tasks:
          - set_fact:
              multi: |
                {{
                  x
                }}
              one_nl: "{{ x }}\\n"
              two_nl: "{{ x }}\\n\\n"
              crlf_nl: "{{ x }}\\r\\n"
              lead_nl: "\\n{{ x }}"
              space_nl: "{{ x }} "
          - debug:
              msg: "MULTI={{ multi | type_debug }} ONE={{ one_nl | type_debug }} TWO={{ two_nl | type_debug }} CRLF={{ crlf_nl | type_debug }} LEAD={{ lead_nl | type_debug }} SPACE={{ space_nl | type_debug }} V={{ multi | to_json }}"
      YAML

    status.success?.must_equal(true)
    output.must_include(%(MULTI=list ONE=list TWO=str CRLF=list LEAD=str SPACE=str))
    output.must_include(%(V=[\\"a\\", \\"b\\"]))
  end
end

describe "set_fact keeps YAML date/datetime literals native (issue #3626)" do
  it "matches Ansible's date/datetime type_debug, str text, whole-span and JSON" do
    # Live-verified vs ansible-playbook 2.21.6 (same playbook in divergence
    # corpus case 3626-date-datetime-facts-keys): unquoted YAML date and
    # datetime literals stay Python date/datetime facts. type_debug names
    # them date/datetime, mixed text renders str(datetime), a whole-span
    # template and to_json use the ISO 'T' form.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - set_fact:
              f_date: 2026-03-10
              f_dt: 2026-03-10 01:02:03
              f_tz: 2026-03-10T01:02:03+00:00
          - debug:
              msg: "{{ f_date | type_debug }} / {{ f_dt | type_debug }} / {{ f_tz | type_debug }}"
          - debug:
              msg: "pre {{ f_dt }} post"
          - debug:
              msg: "{{ f_dt }}"
          - debug:
              msg: "{{ [f_date, f_dt, f_tz] | to_json }}"
      YAML

    status.success?.must_equal(true)
    output.must_include(%("msg": "date / datetime / datetime"))
    output.must_include(%("msg": "pre 2026-03-10 01:02:03 post"))
    output.must_include(%("msg": "2026-03-10T01:02:03"))
    output.must_include(%("msg": "[\\"2026-03-10\\", \\"2026-03-10T01:02:03\\", \\"2026-03-10T01:02:03+00:00\\"]"))
  end
end
