require "../minitest_helper"
require "file_utils"

# Regression specs for the !unsafe/taint family and non-finite float
# rendering. Each playbook is verified against real ansible-core 2.21.6;
# the assertions below pin the observable behaviour that diverged in the
# 2026-12-17 audit (UM-002 family, serializer escaping, safe-half concat,
# trusted-root concat, loop items, template lookup, TF-008 Infinity/NaN).
private UNSAFE_BINARY = File.expand_path("../../bin/krikri-playbook", __DIR__)

private def run_unsafe_spec_playbook(body : String, files : Hash(String, String) = Hash(String, String).new)
  dir = PluginSpecHelper.tmp_path("unsafe-spec-#{Random::Secure.hex(6)}")
  FileUtils.mkdir_p(dir)
  playbook = File.join(dir, "site.yml")
  File.write(playbook, body)
  files.each { |name, content| File.write(File.join(dir, name), content) }
  output = IO::Memory.new
  status = Process.run(
    UNSAFE_BINARY,
    ["-i", "localhost,", "-c", "local", playbook],
    output: output,
    error: output,
    chdir: dir,
  )
  {status, output.to_s}
end

describe "unsafe taint propagation and non-finite float rendering" do
  it "keeps the !unsafe mark on a task-scoped binding when same-text twins exist" do
    status, output = run_unsafe_spec_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          x: "{{ 1 + 1 }}"
        tasks:
          - name: safe play var
            ansible.builtin.debug:
              msg: "{{ x }}"
          - name: tagged twin later
            ansible.builtin.debug:
              msg: "{{ x }}"
            vars:
              x: !unsafe '{{ 1 + 1 }}'
          - name: tagged twin first
            ansible.builtin.debug:
              msg: "{{ x }}"
            vars:
              x: !unsafe '{{ 1 + 1 }}'
          - name: safe task var after
            ansible.builtin.debug:
              msg: "{{ x }}"
            vars:
              x: "{{ 1 + 1 }}"
      YAML
    status.success?.must_equal(true, output)
    output.must_include(%(ok: [localhost] => {\n    "msg": 2\n}))
    output.must_include(%(ok: [localhost] => {\n    "msg": "{{ 1 + 1 }}"\n}))
    # Two safe reads (play var + task var) and two tagged reads (both orders).
    output.scan(/"msg": 2\n/).size.must_equal(2, output)
    output.scan(/"msg": "\{\{ 1 \+ 1 \}\}"\n/).size.must_equal(2, output)
  end

  it "still templates an untagged binding whose text matches a tagged value" do
    status, output = run_unsafe_spec_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          vault_token: abc123
        tasks:
          - name: tagged raw
            ansible.builtin.debug:
              msg: "{{ raw_secret }}"
            vars:
              raw_secret: !unsafe "{{ vault_token }}"
          - name: plain same text
            ansible.builtin.debug:
              msg: "{{ token }}"
            vars:
              token: "{{ vault_token }}"
          - name: plain filter
            ansible.builtin.debug:
              msg: "{{ token | upper }}"
            vars:
              token: "{{ vault_token }}"
      YAML
    status.success?.must_equal(true, output)
    output.must_include(%("msg": "{{ vault_token }}"))
    output.scan(/"msg": "abc123"/).size.must_equal(1, output)
    output.must_include(%("msg": "ABC123"))
  end

  it "keeps hostile quoted and backslashed text verbatim through every serializer" do
    canary = PluginSpecHelper.tmp_path("unsafe-serializer-#{Random::Secure.hex(6)}")
    status, output = run_unsafe_spec_playbook(<<-YAML, {"show.j2" => "{{ hq | to_json }}\n{{ hq | to_yaml }}\n"})
      - hosts: localhost
        gather_facts: false
        vars:
          hq: !unsafe '{{ lookup("pipe", "touch #{canary}") }}'
          hb: !unsafe '{{ lookup("pipe", "echo pwned\\\\n") }}'
        tasks:
          - name: to_json stored
            ansible.builtin.debug:
              msg: "{{ v }}"
            vars:
              v: "{{ hq | to_json }}"
          - name: to_nice_json stored
            ansible.builtin.debug:
              msg: "{{ v }}"
            vars:
              v: "{{ hq | to_nice_json }}"
          - name: to_yaml stored
            ansible.builtin.debug:
              msg: "{{ v }}"
            vars:
              v: "{{ hq | to_yaml }}"
          - name: to_nice_yaml stored
            ansible.builtin.debug:
              msg: "{{ v }}"
            vars:
              v: "{{ hq | to_nice_yaml }}"
          - name: backslash to_json
            ansible.builtin.debug:
              msg: "{{ hb | to_json }}"
          - name: backslash to_yaml
            ansible.builtin.debug:
              msg: "{{ hb | to_yaml }}"
          - name: loop serializer items
            ansible.builtin.debug:
              msg: "{{ item }}"
            loop:
              - "{{ hq | to_json }}"
              - "{{ hq | to_nice_yaml }}"
          - name: template lookup serializer
            ansible.builtin.debug:
              msg: "{{ lookup('template', 'show.j2') }}"
      YAML
    File.exists?(canary).must_equal(false, "hostile serializer output executed a lookup:\n#{output}")
    status.success?.must_equal(true, output)
    output.must_include(%("msg": "\\"{{ lookup(\\\\\\"pipe\\\\\\", \\\\\\"touch #{canary}\\\\\\") }}\\""))
    output.must_include("\"msg\": \"'{{ lookup(\\\"pipe\\\", \\\"touch " + canary)
    output.must_include("echo pwned")
  end

  it "never executes a lookup assembled by concatenating safe halves" do
    canary = PluginSpecHelper.tmp_path("unsafe-safe-halves-#{Random::Secure.hex(6)}")
    status, output = run_unsafe_spec_playbook(<<-YAML, {"halves.j2" => "{{ safea ~ safeb ~ safec }}\n"})
      - hosts: localhost
        gather_facts: false
        vars:
          safea: "{{ '{{' }}"
          safeb: "{{ \\"lookup('pipe', 'touch #{canary}')\\" }}"
          safec: "{{ '}}' }}"
          foo: bar
        tasks:
          - name: scalar task var concat
            ansible.builtin.debug:
              msg: "{{ v }}"
            vars:
              v: "{{ safea ~ safeb ~ safec }}"
          - name: container task var concat
            ansible.builtin.debug:
              msg: "{{ d.k }}"
            vars:
              d:
                k: "{{ safea ~ safeb ~ safec }}"
          - name: loop over task var concat
            ansible.builtin.debug:
              msg: "{{ item }}"
            vars:
              v: "{{ safea ~ safeb ~ safec }}"
            loop: ["{{ v }}"]
          - name: template lookup concat
            ansible.builtin.debug:
              msg: "{{ lookup('template', 'halves.j2') }}"
          - name: pure literal braces task var
            ansible.builtin.debug:
              msg: "{{ v }}"
            vars:
              v: "{{ '{{' ~ ' foo ' ~ '}}' }}"
      YAML
    File.exists?(canary).must_equal(false, "safe-half concatenation executed a lookup:\n#{output}")
    status.success?.must_equal(true, output)
    output.must_include("{{lookup('pipe', 'touch #{canary}')}}")
    output.must_include(%("msg": "{{ foo }}"))
    output.wont_include(%("msg": ""))
  end

  it "keeps module output under a trusted root, loop items and template lookup non-templatable" do
    canary = PluginSpecHelper.tmp_path("unsafe-trusted-root-#{Random::Secure.hex(6)}")
    status, output = run_unsafe_spec_playbook(<<-YAML, {"root.j2" => "{{ r.stdout | to_json }}\n{{ '' ~ r.stdout }}\n"})
      - hosts: localhost
        gather_facts: false
        vars:
          lit: '{{ "{{" }} lookup("pipe", "touch #{canary}") {{ "}}" }}'
        tasks:
          - name: produce hostile stdout
            ansible.builtin.shell: "printf '%s' {{ lit | quote }}"
            register: r
          - name: trusted root concat direct
            ansible.builtin.debug:
              msg: "{{ '' ~ r.stdout }}"
          - name: trusted root concat stored var
            ansible.builtin.debug:
              msg: "{{ v }}"
            vars:
              v: "{{ '' ~ r.stdout }}"
          - name: hostile serializer stored var
            ansible.builtin.debug:
              msg: "{{ v }}"
            vars:
              v: "{{ r.stdout | to_json }}"
          - name: loop hostile module output
            ansible.builtin.debug:
              msg: "{{ item }}"
            loop:
              - "{{ r.stdout }}"
              - "{{ r.stdout | to_json }}"
              - "{{ r.stdout | to_yaml }}"
          - name: template lookup hostile module output
            ansible.builtin.debug:
              msg: "{{ lookup('template', 'root.j2') }}"
      YAML
    File.exists?(canary).must_equal(false, "hostile module output executed a lookup:\n#{output}")
    status.success?.must_equal(true, output)
    output.must_include("{{ lookup(\\\"pipe\\\", \\\"touch #{canary}\\\") }}")
    output.wont_include(%("msg": ""))
  end

  it "renders Infinity and NaN bare like Python/ansible and keeps to_json strict-compatible" do
    status, output = run_unsafe_spec_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: inf msg
            ansible.builtin.debug:
              msg: "{{ 1e308 * 10 }}"
          - name: neg inf msg
            ansible.builtin.debug:
              msg: "{{ -1e308 * 10 }}"
          - name: nan msg
            ansible.builtin.debug:
              msg: "{{ (1e308 * 10) - (1e308 * 10) }}"
          - name: inf in list
            ansible.builtin.debug:
              msg: "{{ [1e308 * 10] }}"
          - name: inf to_json
            ansible.builtin.debug:
              msg: "{{ (1e308 * 10) | to_json }}"
          - name: nan to_json
            ansible.builtin.debug:
              msg: "{{ ((1e308 * 10) - (1e308 * 10)) | to_json }}"
          - name: inf to_yaml
            ansible.builtin.debug:
              msg: "{{ (1e308 * 10) | to_yaml }}"
          - name: inf concat str
            ansible.builtin.debug:
              msg: "x={{ 1e308 * 10 }}"
      YAML
    status.success?.must_equal(true, output)
    output.must_include(%("msg": Infinity))
    output.must_include(%("msg": -Infinity))
    output.must_include(%("msg": NaN))
    output.must_include(%("msg": "Infinity"))
    output.must_include(%("msg": "NaN"))
    output.must_include(%("msg": ".inf\\n"))
    output.must_include(%("msg": "x=inf"))
  end
end
