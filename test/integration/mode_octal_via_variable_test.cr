require "../minitest_helper"

# Runs the compiled binary against a real playbook (real directory
# creation + a real stat), since this bug is specifically about
# TaskExecutor#substitute_task_params, a private method not reachable
# from a unit spec without constructing a whole TaskExecutor.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "mode: piped through a variable that's itself an unquoted-octal YAML literal" do
  it "recovers the octal digits and stays idempotent, matching ansible-playbook" do
    # Real bug found benchmarking geerlingguy.redis: its own "Ensure
    # Redis configuration dir exists." task writes
    # `mode: "{{ redis_conf_dir_mode }}"` where redis_conf_dir_mode:
    # 02770 is defined in vars/Debian.yml. Crystal's own YAML parser
    # (like Ansible's) resolves the unquoted leading-zero literal
    # to the *decimal* Int64 1528 at vars-file parse time - a leading-
    # zero direct `mode: 0640` literal already gets its octal digits
    # recovered (see playbook_parser/module_params.cr's own comment on that fix), but
    # piping the same decimal-converted int through a variable and a
    # bare `{{ }}` template bypassed that recovery entirely:
    # #substitute_task_params just stringified the decimal Int64 as
    # "1528" verbatim. file.cr's own mode parser (`\A0?[0-7]{3,4}\z`)
    # rejects "1528" outright (an 8 isn't a valid octal digit), so it
    # fell through to the symbolic-mode branch and shelled out to
    # `chmod 1528 <path>` - an invalid mode chmod silently ignores
    # (rescued), leaving the directory at whatever Dir.mkdir_p's own
    # default happened to produce, and reporting "changed" on every
    # subsequent run since the (never-applied) target mode could never
    # match the real one.
    dir = File.tempname("mode-octal-via-variable")
    playbook = File.tempname("mode-octal-via-variable", ".yml")
    File.write(playbook, <<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        vars:
          my_mode: 02770
        tasks:
          - name: make dir
            ansible.builtin.file:
              path: #{dir}
              state: directory
              mode: "{{ my_mode }}"
      YAML

    output1 = IO::Memory.new
    status1 = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output1, error: output1)
    status1.success?.must_equal(true)

    stat_output = IO::Memory.new
    Process.run("stat", ["-c", "%a", dir], output: stat_output)
    stat_output.to_s.strip.must_equal("2770")

    # Idempotency: a second run against the now-correctly-set directory
    # must report no change, not "changed" forever.
    output2 = IO::Memory.new
    status2 = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output2, error: output2)
    status2.success?.must_equal(true)
    output2.to_s.wont_include("changed=1")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    Dir.delete(dir) if dir && Dir.exists?(dir)
  end

  it "does not re-reformat an int mode that was already decimal-coerced from an octal-style STRING" do
    # Real bug found live-verifying the Jinja engine convergence work against
    # dev-sec os_hardening on a real host: its own dynamic `set_fact: "{{
    # item.key }}": "{{ item.value }}"` (see plugins/set_fact.cr's own
    # `coerce`) decimal-parses an already-octal-style STRING like "1777"
    # into the int 1777 directly - no YAML octal-literal parsing
    # involved at all, unlike the case above. Reformatting that int via
    # `to_s(8)` (as if it were a YAML-octal-derived decimal, like the
    # 1528 case above) treats 1777's decimal VALUE as needing
    # re-expression in octal, producing "3361" instead of the original
    # "1777" - a real corrupted chmod on `/dev/shm`/`/tmp`/`/var/tmp`
    # directories. Since "1777" already looks like a valid octal mode on
    # its own (all digits 0-7, 3-4 of them), it must be used as-is, not
    # reformatted.
    #
    # Reproduces os_hardening's own real shape:
    #   `os_hardening_set_os_variables.yml` walks `os_vars` via
    #   `with_dict` (which binds the loop item to the dict's own
    #   {key, value} pair, the `dict2items` representation), then
    #   `set_fact: "{{ item.key }}": "{{ item.value }}"` per item.
    #   `dict2items` is now implemented in `FilterEngine` (was a
    #   passthrough before, which made this exact shape silently
    #   test-nothing in the spec - see KNOWN_MISSING.md's 0.9.339 entry
    #   and the `0.9.346` round-24 open-scope-cuts note in README.md
    #   for the history).
    dir = File.tempname("mode-decimal-coerced-octal")
    playbook = File.tempname("mode-decimal-coerced-octal", ".yml")
    File.write(playbook, <<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        vars:
          os_vars:
            dir_a: "1777"
            dir_b: "0755"
        tasks:
          - name: set_fact decimal-coerces each os_vars value via the os_hardening shape
            ansible.builtin.set_fact:
              "{{ item.key }}": "{{ item.value }}"
            loop: "{{ os_vars | dict2items }}"
          - name: make dir_a
            ansible.builtin.file:
              path: #{dir}_a
              state: directory
              mode: "{{ dir_a }}"
          - name: make dir_b
            ansible.builtin.file:
              path: #{dir}_b
              state: directory
              mode: "{{ dir_b }}"
      YAML

    output1 = IO::Memory.new
    status1 = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output1, error: output1)
    status1.success?.must_equal(true)

    # dir_a: the decimal-coerced-from-string case (the actual bug) -
    # "1777" must stay "1777", not be re-reformatted to "3361".
    stat_output = IO::Memory.new
    Process.run("stat", ["-c", "%a", "#{dir}_a"], output: stat_output)
    stat_output.to_s.strip.must_equal("1777")

    # dir_b: a value that LOOKS like a leading-zero octal after
    # decimal-coercion too - "0755" -> int 755. set_fact's own coercion
    # keeps octal-mode-shaped strings strings (see plugins/set_fact.cr),
    # so the executor's `'%04o'` reformat never sees an int here at all -
    # the mode goes through as the string "0755" and applies 0755, the
    # correct value. This dir_b assertion just confirms the dir_a fix
    # didn't regress the leading-zero decimal-coercion case.
    stat_output2 = IO::Memory.new
    Process.run("stat", ["-c", "%a", "#{dir}_b"], output: stat_output2)
    stat_output2.to_s.strip.must_equal("755")

    # Idempotency: the already-correctly-set directories must not be
    # re-formatted/re-chmod'd on a second run.
    output2 = IO::Memory.new
    status2 = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output2, error: output2)
    status2.success?.must_equal(true)
    output2.to_s.wont_include("changed=1")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    if dir
      Dir.delete("#{dir}_a") if Dir.exists?("#{dir}_a")
      Dir.delete("#{dir}_b") if Dir.exists?("#{dir}_b")
    end
  end

  it "recovers the octal digits even when the int's own decimal digits coincidentally look octal-valid (0640 -> 416)" do
    # Real bug found benchmarking geerlingguy.redis (round 810117, a
    # 400-role regression sweep): its vars/Debian.yml defines
    # `redis_conf_mode: 0640` - an UNQUOTED YAML literal Crystal parses
    # to the decimal Int64 416. The old disambiguator only reformatted
    # an int mode via to_s(8) when the int's own DECIMAL digits did NOT
    # already look like a valid octal mode - but 0640's decimal 416,
    # 0644's decimal 420 and 0777's decimal 511 all coincidentally have
    # octal-only digits, so the literal digits "416" were used as-is:
    # the config file was chmod'd to octal 416 (-r----xrw-) instead of
    # 0640. Never converged either - redis-server's own postinst chmods
    # the config 640 on install, so every warm run saw 640 vs the
    # (wrongly-rendered) target 416 and re-chmod'd - changed: true on
    # every warm run where ansible-playbook (whose module receives
    # the native int and does `'%04o' % mode` itself) stays ok. The fix
    # (see substitute_task_params's key == "mode" comment) always
    # reformats via to_s(8), which round-trips ANY YAML-octal-derived
    # int back to its original digits exactly.
    dir = File.tempname("mode-octal-416")
    playbook = File.tempname("mode-octal-416", ".yml")
    File.write(playbook, <<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        vars:
          redis_conf_mode: 0640
        tasks:
          - name: make dir
            ansible.builtin.file:
              path: #{dir}
              state: directory
              mode: "{{ redis_conf_mode }}"
      YAML

    output1 = IO::Memory.new
    status1 = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output1, error: output1)
    status1.success?.must_equal(true)

    stat_output = IO::Memory.new
    Process.run("stat", ["-c", "%a", dir], output: stat_output)
    stat_output.to_s.strip.must_equal("640")

    output2 = IO::Memory.new
    status2 = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output2, error: output2)
    status2.success?.must_equal(true)
    output2.to_s.wont_include("changed=1")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    Dir.delete(dir) if dir && Dir.exists?(dir)
  end

  it "keeps a non-permission async_status mode's decimal text, literal and templated" do
    # The octal rescue is scoped to the permission-style modules by the
    # real argspec: async_status's `mode` is a str-typed choices param
    # (status/cleanup), so real ansible-playbook fails
    # `async_status: mode: 36` with "got: 36" (live-verified vs 2.19.11)
    # - not the octal reformat "got: 044" krikri used to print, for the
    # literal AND the bare-`{{ }}` templated int (issue #759).
    playbook = File.tempname("async-status-mode", ".yml")
    File.write(playbook, <<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        vars:
          m: 36
        tasks:
          - name: literal int mode
            ansible.builtin.async_status:
              jid: unxbnm
              mode: 36
            ignore_errors: true
          - name: templated int mode
            ansible.builtin.async_status:
              jid: unxbnm
              mode: "{{ m }}"
            ignore_errors: true
    YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    status.success?.must_equal(true)
    text = output.to_s
    text.must_include("value of mode must be one of: status, cleanup, got: 36")
    text.wont_include("got: 044")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end
end
