require "../minitest_helper"
require "file_utils"

# The `[WARNING]: Encountered N template error(s).` blocks behind a task
# NAME's marker render, byte-compared against ansible-core 2.19.11:
#
# - the Origin points at the DEFINING site of the failing value - the
#   task's own file (role tasks file or include_tasks: target included)
#   for a direct `{{ undefined }}`, but a nested variable's own
#   definition site (role vars/defaults, play vars, the inventory line,
#   a `-e` extra var, a role param's playbook entry) once the render
#   recurses into it. (andrewrothstein.nats, round 2300765)
# - the error counter is shared across the nested templating contexts of
#   one name render and restarts per task; a nested MULTI-part value's
#   context completes (and numbers its errors) before the enclosing
#   context's own errors, while a nested SINGLE-expression value's
#   failure joins the enclosing context in occurrence order.
# - inventory-line origins print WITHOUT a column and underline the
#   whole line; `-e` origins print `Origin: <CLI option '-e'>` with the
#   raw value excerpted and no caret.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "task name template error warning blocks" do
  # Issue #210 - a name that splices a failing variable's value into a
  # complex expression (`{{ ', '.join(base_list) }}`). Ansible fails the
  # whole span and banners one `<< error 1 - ... >>` marker; the marker
  # must not be re-templated as a string (banner-per-character).
  it "banners a span over a failing variable as one error marker" do
    src_dir = File.tempname("name-warn-span-join")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          base_list: "{{ [undef_name] + extra_list }}"
          extra_list: []
        tasks:
          - name: Groups {{ ', '.join(base_list) }} created
            ansible.builtin.debug:
              msg: hi
            ignore_errors: true
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    stdout = output.to_s
    stdout.must_include("TASK [Groups << error 1 - 'undef_name' is undefined >> created]")
    stdout.wont_include("TASK [Groups <, <,")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  # Issue #710 - a name attribute-miss on a template-valued var is typed by
  # what the var renders to (a list here), not by its rendered text ('str').
  it "types an attribute miss on a template-valued variable by its rendered value" do
    src_dir = File.tempname("name-warn-rendered-type")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          lnk: "{{ tbl['nope'] | default(tbl['default']) }}"
          tbl:
            default: []
        tasks:
          - name: Link {{ lnk.src }} to {{ lnk.dest }}
            ansible.builtin.debug:
              msg: hi
            when: lnk.src is defined
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    stdout = output.to_s
    stdout.must_include("error 1 - object of type 'list' has no attribute 'src'")
    stdout.must_include("error 2 - object of type 'list' has no attribute 'dest'")
    stdout.wont_include("object of type 'str'")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  # Issue #500 - when the failing value IS one bare reference (`lst:
  # '{{ nosuch }}'`), a method-call span does not truncate the name the
  # way an operator-combining span does: real splices the marker in and
  # keeps rendering the rest of the name, with no "template potentially
  # truncated" error added.
  it "keeps rendering the name after a method-call span's bare-reference value fails" do
    src_dir = File.tempname("name-warn-join-bare-value")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          lst: "{{ nosuch }}"
        tasks:
          - name: Test whether files for {{ ', '.join(lst) }} exist
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    text.must_include("TASK [Test whether files for << error 1 - 'nosuch' is undefined >> exist]")
    text.must_include("[WARNING]: Encountered 1 template error.")
    text.wont_include("template potentially truncated")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "points a role task's direct name error at the role tasks file" do
    src_dir = File.tempname("name-warn-role-task")
    Dir.mkdir_p(File.join(src_dir, "roles", "e2", "tasks"))
    Dir.mkdir_p(File.join(src_dir, "roles", "e2", "defaults"))
    File.write(File.join(src_dir, "roles", "e2", "tasks", "main.yml"), <<-YAML)
      ---
      - name: Direct {{ undef_direct }} here
        ansible.builtin.debug:
          msg: hi
      - name: Via default {{ dv }}
        ansible.builtin.debug:
          msg: hi
      YAML
    File.write(File.join(src_dir, "roles", "e2", "defaults", "main.yml"), <<-YAML)
      dv: "{{ undef_dv }}"
      YAML
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - e2
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    stderr = output.to_s
    # Byte-identical to real 2.19.11: value-token column (9 = right after
    # `- name: `), 2 context lines, caret under the value start.
    stderr.must_include("error 1 - 'undef_direct' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "roles", "e2", "tasks", "main.yml"))}:2:9\n\n1 ---\n2 - name: Direct {{ undef_direct }} here\n          ^ column 9\n\n")
    # The role's defaults file is the origin for a var it defines.
    stderr.must_include("error 1 - 'undef_dv' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "roles", "e2", "defaults", "main.yml"))}:1:5\n\n1 dv: \"{{ undef_dv }}\"\n      ^ column 5\n\n")
    # Numbering restarts per task.
    stderr.must_include("[WARNING]: Encountered 1 template error.")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "points an included file task's name error at the included file" do
    src_dir = File.tempname("name-warn-included")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "inc.yml"), <<-YAML)
      ---
      - name: In inc {{ undef_inc }}
        ansible.builtin.debug:
          msg: hi
      YAML
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.builtin.include_tasks: inc.yml
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    output.to_s.must_include("error 1 - 'undef_inc' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "inc.yml"))}:2:9")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "splits a nested var chain into per-defining-file blocks with real's numbering (nats)" do
    src_dir = File.tempname("name-warn-nats")
    Dir.mkdir_p(File.join(src_dir, "roles", "wb", "tasks"))
    Dir.mkdir_p(File.join(src_dir, "roles", "wb", "vars"))
    File.write(File.join(src_dir, "roles", "wb", "vars", "main.yml"), <<-YAML)
      ---
      nats_install_dir: "{{ nats_parent_install_dir }}/{{ nats_name }}"
      nats_name: "{{ nats_app }}-{{ nats_ver }}-{{ nats_platform }}"
      nats_platform: linux-amd64
      YAML
    File.write(File.join(src_dir, "roles", "wb", "tasks", "main.yml"), <<-YAML)
      - name: Look for nats app in {{ nats_install_dir }}
        ansible.builtin.debug:
          msg: hello
      YAML
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - wb
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    vars_path = File.expand_path(File.join(src_dir, "roles", "wb", "vars", "main.yml"))
    # Two blocks, in real's order: the nats_name context's errors first
    # (numbered 1,2 - it completes before its enclosing context), then
    # the nats_install_dir context's own error (3). Real excerpts each
    # block at the failing value's own line.
    text.must_include("[WARNING]: Encountered 2 template errors.\nerror 1 - 'nats_app' is undefined\nerror 2 - 'nats_ver' is undefined\nOrigin: #{vars_path}:3:12\n\n1 ---\n2 nats_install_dir: \"{{ nats_parent_install_dir }}/{{ nats_name }}\"\n3 nats_name: \"{{ nats_app }}-{{ nats_ver }}-{{ nats_platform }}\"\n             ^ column 12\n\n")
    text.must_include("[WARNING]: Encountered 1 template error.\nerror 3 - 'nats_parent_install_dir' is undefined\nOrigin: #{vars_path}:2:19\n\n1 ---\n2 nats_install_dir: \"{{ nats_parent_install_dir }}/{{ nats_name }}\"\n                    ^ column 19\n\n")
    # The banner's marker numbers match the blocks (3 before 1,2).
    text.must_include("TASK [wb : Look for nats app in << error 3 - 'nats_parent_install_dir' is undefined >>/<< error 1 - 'nats_app' is undefined >>-<< error 2 - 'nats_ver' is undefined >>-linux-amd64]")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "numbers a direct name error before a play-var single-expression error" do
    src_dir = File.tempname("name-warn-play-vars")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          playv: "{{ undef_pv }}"
        tasks:
          - name: N {{ v1 }} P {{ playv }}
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    # Occurrence order across both origins: the name-level error (1,
    # name value column 13) then the play var's own definition (2, value
    # column 12 = the quote). A single-expression nested value joins the
    # enclosing context instead of opening its own.
    text.must_include("error 1 - 'v1' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:7:13")
    text.must_include("error 2 - 'undef_pv' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:5:12")
    text.must_include("TASK [N << error 1 - 'v1' is undefined >> P << error 2 - 'undef_pv' is undefined >>]")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "points an inventory var error at the inventory line with a full-line caret" do
    src_dir = File.tempname("name-warn-inventory")
    Dir.mkdir_p(src_dir)
    inv = File.join(src_dir, "hosts.ini")
    File.write(inv, <<-INI)
      localhost ansible_connection=local invv="{{ undef_inv }}"
      INI
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: use {{ invv }}
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", inv, "pb.yml"], output: output, error: output, chdir: src_dir)

    # Real prints no column for an inventory origin and underlines the
    # whole line (verified against 2.19.11, including the 2-digit-line
    # label width).
    line = "localhost ansible_connection=local invv=\"{{ undef_inv }}\""
    output.to_s.must_include("error 1 - 'undef_inv' is undefined\nOrigin: #{File.expand_path(inv)}:1\n\n1 #{line}\n  #{"^" * line.size}\n\n")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "labels an extra-var error Origin: <CLI option '-e'>" do
    src_dir = File.tempname("name-warn-extra-vars")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: use {{ ev }}
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "-e", %({"ev": "{{ undef_ev }}"}), "pb.yml"], output: output, error: output, chdir: src_dir)

    output.to_s.must_include("error 1 - 'undef_ev' is undefined\nOrigin: <CLI option '-e'>\n\n{{ undef_ev }}\n\n")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "points a role param error at the playbook roles: entry" do
    src_dir = File.tempname("name-warn-role-param")
    Dir.mkdir_p(File.join(src_dir, "roles", "e9", "tasks"))
    Dir.mkdir_p(File.join(src_dir, "roles", "e9", "vars"))
    File.write(File.join(src_dir, "roles", "e9", "vars", "main.yml"), <<-YAML)
      rp2: "{{ undef_rp2 }}"
      YAML
    File.write(File.join(src_dir, "roles", "e9", "tasks", "main.yml"), <<-YAML)
      - name: use {{ rp }} and {{ rp2 }}
        ansible.builtin.debug:
          msg: hi
      YAML
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - role: e9
            vars:
              rp: "{{ undef_rp }}"
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    text.must_include("error 1 - 'undef_rp' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:7:13")
    text.must_include("error 2 - 'undef_rp2' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "roles", "e9", "vars", "main.yml"))}:1:6")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "dedups identical blocks across repeated tasks" do
    src_dir = File.tempname("name-warn-dedup")
    Dir.mkdir_p(src_dir)
    inv = File.join(src_dir, "hosts.ini")
    File.write(inv, <<-INI)
      localhost2 ansible_connection=local invv2="{{ undef_inv2 }}"
      INI
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost2
        connection: local
        gather_facts: false
        tasks:
          - name: use {{ invv2 }}
            ansible.builtin.debug:
              msg: hi
          - name: use {{ invv2 }}
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", inv, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    text.must_include("error 1 - 'undef_inv2' is undefined")
    # Identical warning text displays once, like real's Display.warning
    # dedup (verified: the second identical task prints no block).
    text.scan("Origin: #{File.expand_path(inv)}:1").size.must_equal(1)
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "points a block vars error at the block's vars entry, not the task line" do
    src_dir = File.tempname("name-warn-block-vars")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - block:
              - name: B {{ bv }}
                ansible.builtin.debug:
                  msg: hi
            vars:
              bv: "{{ undef_bv }}"
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    # Real points the Origin at the block's own `vars:` value, not at
    # the nested task's name line (verified byte-for-byte against
    # 2.19.11 with this exact layout).
    output.to_s.must_include("error 1 - 'undef_bv' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:10:13\n\n 8             msg: hi\n 9       vars:\n10         bv: \"{{ undef_bv }}\"\n               ^ column 13\n\n")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "points an include_vars value error at the included file" do
    src_dir = File.tempname("name-warn-include-vars")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "iv.yml"), <<-YAML)
      ivv: "{{ undef_ivv }}"
      YAML
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.builtin.include_vars:
              file: iv.yml
          - name: V {{ ivv }}
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    output.to_s.must_include("error 1 - 'undef_ivv' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "iv.yml"))}:1:6\n\n1 ivv: \"{{ undef_ivv }}\"\n       ^ column 6\n\n")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "points an -e @file value error at the file's value position" do
    src_dir = File.tempname("name-warn-extra-file")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "extra.yml"), <<-YAML)
      evf: "{{ undef_evf }}"
      YAML
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: X {{ evf }}
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "-e", "@extra.yml", "pb.yml"], output: output, error: output, chdir: src_dir)

    # NOT `Origin: <CLI option '-e'>` - the file's own value position,
    # with the usual excerpt + caret (verified against 2.19.11).
    output.to_s.must_include("error 1 - 'undef_evf' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "extra.yml"))}:1:6\n\n1 evf: \"{{ undef_evf }}\"\n       ^ column 6\n\n")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "renders a k=v extra var and reports the CLI origin" do
    src_dir = File.tempname("name-warn-extra-kv")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: E {{ ev }}
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    # The k=v value's jinja2 block is parsed whole (real renders the
    # chain, erroring on undef_ev) rather than treated as literal text.
    Process.run(BINARY, ["-i", INVENTORY, "-e", "ev={{ undef_ev }}", "pb.yml"], output: output, error: output, chdir: src_dir)

    output.to_s.must_include("error 1 - 'undef_ev' is undefined\nOrigin: <CLI option '-e'>\n\n{{ undef_ev }}\n\n")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "points an include_role vars error at the playbook's vars entry and keeps the written action in the banner" do
    src_dir = File.tempname("name-warn-include-role-vars")
    Dir.mkdir_p(File.join(src_dir, "roles", "ic", "tasks"))
    File.write(File.join(src_dir, "roles", "ic", "tasks", "main.yml"), <<-YAML)
      - name: C {{ icv }}
        ansible.builtin.debug:
          msg: hi
      YAML
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.builtin.include_role:
              name: ic
            vars:
              icv: "{{ undef_icv }}"
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    # The include itself succeeds; the CHILD task's name render carries
    # the marker, with the Origin at the playbook's vars: entry
    # (pb.yml line 8, value column 14).
    text.must_include("error 1 - 'undef_icv' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:8:14\n\n6         name: ic\n7       vars:\n8         icv: \"{{ undef_icv }}\"\n               ^ column 14\n\n")
    # An unnamed include_role's banner keeps the action AS WRITTEN
    # (real: "TASK [ansible.builtin.include_role : ic]").
    text.must_include("TASK [ansible.builtin.include_role : ic] ")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "keeps an unnamed include_role's banner role name RAW, never rendered" do
    # Real's IncludeRole#get_name prints "%s : %s" % (action, raw role
    # arg) - the role-name argument is never rendered in the banner
    # (live-verified vs 2.19.11: `include_role: name: "{{ rname }}"`
    # banners `TASK [ansible.builtin.include_role : {{ rname }}]`, even
    # when the include succeeds - and identically when it is when:-
    # skipped; issue #828). An explicit task-level `name:` still
    # renders, like real's own named-task banner.
    src_dir = File.tempname("name-raw-include-role-banner")
    Dir.mkdir_p(File.join(src_dir, "roles", "ic", "tasks"))
    File.write(File.join(src_dir, "roles", "ic", "tasks", "main.yml"), <<-YAML)
      - name: ic task
        ansible.builtin.debug:
          msg: hi
      YAML
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          rname: ic
        tasks:
          - ansible.builtin.include_role:
              name: "{{ rname }}"
          - name: named wrapper for {{ rname }}
            ansible.builtin.include_role:
              name: "{{ rname }}"
          - ansible.builtin.include_role:
              name: "{{ nope_rname }}"
            when: false
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    text.must_include("TASK [ansible.builtin.include_role : {{ rname }}] ")
    text.wont_include("TASK [ansible.builtin.include_role : ic]")
    # The named include_role's own `name:` still renders like real.
    text.must_include("TASK [named wrapper for ic] ")
    # A when:-skipped unnamed include_role keeps the raw banner too.
    text.must_include("TASK [ansible.builtin.include_role : {{ nope_rname }}] ")
    text.must_include("skipping: [localhost]")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "points an import_role vars error at the playbook's vars entry" do
    src_dir = File.tempname("name-warn-import-role-vars")
    Dir.mkdir_p(File.join(src_dir, "roles", "ir", "tasks"))
    File.write(File.join(src_dir, "roles", "ir", "tasks", "main.yml"), <<-YAML)
      - name: Q {{ irq }}
        ansible.builtin.debug:
          msg: hi
      YAML
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.builtin.import_role:
              name: ir
            vars:
              irq: "{{ undef_irq }}"
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    output.to_s.must_include("error 1 - 'undef_irq' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:8:14\n\n6         name: ir\n7       vars:\n8         irq: \"{{ undef_irq }}\"\n               ^ column 14\n\n")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "treats a handler whose name fails to template as unusable (warning + not-found abort, no error block)" do
    src_dir = File.tempname("name-warn-handler-unusable")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          hv2: "{{ undef_hv2 }}"
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: hi
            changed_when: true
            notify: h1
        handlers:
          - name: HH {{ hv2 }}
            ansible.builtin.debug:
              msg: ran
      YAML

    stdout_io = IO::Memory.new
    stderr_io = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: stdout_io, error: stderr_io, chdir: src_dir)

    # Real never runs the handler: the unusable-name warning (not the
    # task-name template-error block) plus the not-found abort, both on
    # STDERR; rc=1; no recap.
    stderr_io.to_s.must_equal("[WARNING]: Handler 'HH {{ hv2 }}' is unusable because it has no listen topics and the name could not be templated (host-specific variables are not supported in handler names). The error: 'undef_hv2' is undefined\n[ERROR]: The requested handler 'h1' was not found in either the main handlers list nor in the listening handlers list\n")
    refute(stdout_io.to_s.includes?("RUNNING HANDLER"))
    refute(stdout_io.to_s.includes?("Origin:"))
    status.exit_code.must_equal 1
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "renders a templated handler name once at play level across notify and flush (#3500)" do
    src_dir = File.tempname("name-warn-handler-render-once")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "count.txt"), "0\n")
    File.write(File.join(src_dir, "bump.py"), <<-PY)
      import pathlib
      p = pathlib.Path("count.txt")
      n = int(p.read_text()) + 1
      p.write_text(str(n))
      print("counted" + str(n))
      PY
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          hname: "{{ lookup('pipe', 'python3 bump.py') }}"
        tasks:
          - name: trigger one
            ansible.builtin.debug:
              msg: hi
            changed_when: true
            notify: topic1
          - name: trigger two
            ansible.builtin.debug:
              msg: hi
            changed_when: true
            notify: topic1
        handlers:
          - name: "{{ hname }} {{ undef_h }}"
            listen: topic1
            ansible.builtin.debug:
              msg: handler ran
      YAML

    stdout_io = IO::Memory.new
    stderr_io = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: stdout_io, error: stderr_io, chdir: src_dir)

    status.exit_code.must_equal 0
    stdout_io.to_s.must_include("handler ran")
    stdout_io.to_s.must_include("RUNNING HANDLER [counted2")
    stdout_io.to_s.wont_include("counted3")
    stdout_io.to_s.wont_include("counted4")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "treats a handler name referencing a HOST var as unusable (host vars are not in scope)" do
    src_dir = File.tempname("name-warn-handler-hostvar")
    Dir.mkdir_p(File.join(src_dir, "inv", "host_vars"))
    File.write(File.join(src_dir, "inv", "hosts.ini"), "localhost ansible_connection=local\n")
    File.write(File.join(src_dir, "inv", "host_vars", "localhost.yml"), <<-YAML)
      hfail: "{{ undef_hf }}"
      YAML
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: hi
            changed_when: true
            notify: h1
        handlers:
          - name: HH {{ hfail }}
            ansible.builtin.debug:
              msg: ran
      YAML

    stderr_io = IO::Memory.new
    stdout_io = IO::Memory.new
    Process.run(BINARY, ["-i", File.join(src_dir, "inv", "hosts.ini"), "pb.yml"], output: stdout_io, error: stderr_io, chdir: src_dir)

    # Live-verified vs 2.19.11: handler-name templating sees NO
    # host-scoped variables at all, so even a resolvable host var makes
    # the handler unusable.
    stderr_io.to_s.must_include("Handler 'HH {{ hfail }}' is unusable because it has no listen topics and the name could not be templated (host-specific variables are not supported in handler names). The error: 'hfail' is undefined")
    stderr_io.to_s.must_include("[ERROR]: The requested handler 'h1' was not found in either the main handlers list nor in the listening handlers list")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "numbers a later nested multi-part context before the enclosing context's errors" do
    src_dir = File.tempname("name-warn-context-order")
    Dir.mkdir_p(File.join(src_dir, "roles", "e11", "tasks"))
    Dir.mkdir_p(File.join(src_dir, "roles", "e11", "vars"))
    File.write(File.join(src_dir, "roles", "e11", "vars", "main.yml"), <<-YAML)
      dx: "{{ undef_d }} {{ ex }} {{ mx }}"
      ex: "{{ undef_e }}"
      mx: "{{ undef_m }} tail"
      YAML
    File.write(File.join(src_dir, "roles", "e11", "tasks", "main.yml"), <<-YAML)
      - name: use {{ dx }}
        ansible.builtin.debug:
          msg: hi
      YAML
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - e11
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    # mx's multi-part context completes mid-render and numbers its error
    # first; dx's own collected errors follow in occurrence order
    # (verified byte-identical against 2.19.11, banner included).
    text.must_include("error 1 - 'undef_m' is undefined")
    text.must_include("error 2 - 'undef_d' is undefined")
    text.must_include("error 3 - 'undef_e' is undefined")
    text.must_include("TASK [e11 : use << error 2 - 'undef_d' is undefined >> << error 3 - 'undef_e' is undefined >> << error 1 - 'undef_m' is undefined >> tail]")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "propagates a chained failing value inside a complex name span, then truncates" do
    src_dir = File.tempname("name-warn-chain-complex")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          badvar: "{{ undefined_deep }}"
        tasks:
          - name: "{{ 'pre-' ~ badvar ~ '-post' }}"
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    pb = File.expand_path(File.join(src_dir, "pb.yml"))
    # Live-verified vs 2.19.11 (c03 probe): the value's own error numbers
    # first at its defining site, then the aborted name run adds one
    # "template potentially truncated" error at the name's own site - two
    # blocks, because the origins differ - and the whole name becomes the
    # two markers.
    text.must_include("[WARNING]: Encountered 1 template error.\nerror 1 - 'undefined_deep' is undefined\nOrigin: #{pb}:6:13\n\n4   gather_facts: false\n5   vars:\n6     badvar: \"{{ undefined_deep }}\"\n              ^ column 13\n\n")
    text.must_include("[WARNING]: Encountered 1 template error.\nerror 2 - template potentially truncated\nOrigin: #{pb}:8:13\n\n6     badvar: \"{{ undefined_deep }}\"\n7   tasks:\n8     - name: \"{{ 'pre-' ~ badvar ~ '-post' }}\"\n              ^ column 13\n\n")
    text.must_include("TASK [<< error 1 - 'undefined_deep' is undefined >><< error 2 - template potentially truncated >>]")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "truncates a complex name span whose plain undefined aborts the run" do
    src_dir = File.tempname("name-warn-truncate-plain")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: "{{ 'pre-' ~ badone ~ '-mid-' ~ badtwo ~ '-post' }}"
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    # Live-verified vs 2.19.11 (c21 probe): the abort at badone means
    # badtwo is never evaluated - one block, two errors, markers-only
    # name.
    text.must_include("[WARNING]: Encountered 2 template errors.\nerror 1 - 'badone' is undefined\nerror 2 - template potentially truncated\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:6:13\n\n4   gather_facts: false\n5   tasks:\n6     - name: \"{{ 'pre-' ~ badone ~ '-mid-' ~ badtwo ~ '-post' }}\"\n              ^ column 13\n\n")
    text.must_include("TASK [<< error 1 - 'badone' is undefined >><< error 2 - template potentially truncated >>]")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  # Issue #836 (clusterfrak.bind) - a name shaped as an inline conditional
  # whose undefined reference is the CONDITION (`{{ 'A' if is_aws else
  # 'B' }}`): evaluating an undefined condition raises mid-stream, which
  # appends one "template potentially truncated" error after the error
  # marker - both in the banner and in one same-origin warning block.
  it "truncates an inline-conditional name whose undefined condition aborts the run" do
    src_dir = File.tempname("name-warn-cond-undef")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: "{{ 'AWS' if is_aws else 'Non-AWS' }}"
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    text.must_include("[WARNING]: Encountered 2 template errors.\nerror 1 - 'is_aws' is undefined\nerror 2 - template potentially truncated\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:6:13")
    text.must_include("TASK [<< error 1 - 'is_aws' is undefined >><< error 2 - template potentially truncated >>]")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  # The not-taken else branch never evaluates in real, so its failure
  # becomes the template's single value marker WITHOUT a truncation error.
  it "does not truncate an inline-conditional name failing in the not-taken else branch" do
    src_dir = File.tempname("name-warn-cond-else")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: "{{ 'AWS' if false else is_aws }}"
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    text.must_include("[WARNING]: Encountered 1 template error.\nerror 1 - 'is_aws' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:6:13")
    text.must_include("TASK [<< error 1 - 'is_aws' is undefined >>]")
    text.wont_include("template potentially truncated")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  # Issue #3248 (piatrou.user): an inline conditional whose else arm fails
  # names only that arm and never truncates, even when its guard contains
  # `and` - the guard is not an operand combined with the failing arm.
  it "does not truncate an inline-conditional name failing in its else arm when the guard uses and" do
    src_dir = File.tempname("name-warn-cond-with-guard-and")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: "{{ user_group.base if user_group is defined and 'base' in user_group else user_name }}"
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    text.must_include("[WARNING]: Encountered 1 template error.\nerror 1 - 'user_name' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:6:13")
    text.must_include("TASK [<< error 1 - 'user_name' is undefined >>]")
    text.wont_include("'user_group' is undefined")
    text.wont_include("template potentially truncated")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  # A nested else-chain condition (`... else 'B' if u2 else 'C'`) fails in
  # the second condition once the first is False - still a mid-stream
  # condition raise, still truncated.
  it "truncates a failing nested else-chain condition in a name" do
    src_dir = File.tempname("name-warn-cond-chain")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: "{{ 'A' if false else 'B' if u2 else 'C' }}"
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    text.must_include("TASK [<< error 1 - 'u2' is undefined >><< error 2 - template potentially truncated >>]")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  # A condition whose reference's OWN value is a failing template aborts
  # too: the value's error keeps the value's defining origin while the
  # truncation error lands at the name's own site - two warning blocks.
  it "truncates an inline-conditional name whose condition value itself fails" do
    src_dir = File.tempname("name-warn-cond-value")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          cond: "{{ nosuch }}"
        tasks:
          - name: "{{ 'A' if cond else 'B' }}"
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    pb = File.expand_path(File.join(src_dir, "pb.yml"))
    text.must_include("[WARNING]: Encountered 1 template error.\nerror 1 - 'nosuch' is undefined\nOrigin: #{pb}:6:11")
    text.must_include("[WARNING]: Encountered 1 template error.\nerror 2 - template potentially truncated\nOrigin: #{pb}:8:13")
    text.must_include("TASK [<< error 1 - 'nosuch' is undefined >><< error 2 - template potentially truncated >>]")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "keeps output rendered before an aborting span and skips the rest" do
    src_dir = File.tempname("name-warn-abort-order")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: "{{ 'ok' }} {{ 'a' ~ u1 ~ 'b' }}"
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    # Live-verified vs 2.19.11 (p14 probe): prior spans' output survives
    # the abort, the failing span contributes its error plus the
    # truncation error in one same-origin block.
    text.must_include("[WARNING]: Encountered 2 template errors.\nerror 1 - 'u1' is undefined\nerror 2 - template potentially truncated\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:6:13")
    text.must_include("TASK [ok << error 1 - 'u1' is undefined >><< error 2 - template potentially truncated >>]")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "renders a multi-part failing value inline inside a complex span without truncating" do
    src_dir = File.tempname("name-warn-multipart-complex")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          badvar: "{{ undef_a }} {{ undef_b }}"
        tasks:
          - name: "{{ 'x-' ~ badvar ~ '-y' }}"
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    # Live-verified vs 2.19.11 (p6 probe): the multi-part value renders
    # chunk-wise with inline markers, the enclosing span's literals
    # survive, and there is NO truncation error.
    text.must_include("[WARNING]: Encountered 2 template errors.\nerror 1 - 'undef_a' is undefined\nerror 2 - 'undef_b' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:6:13\n\n4   gather_facts: false\n5   vars:\n6     badvar: \"{{ undef_a }} {{ undef_b }}\"\n              ^ column 13\n\n")
    text.must_include("TASK [x-<< error 1 - 'undef_a' is undefined >> << error 2 - 'undef_b' is undefined >>-y]")
    text.wont_include("template potentially truncated")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "numbers a registered attribute miss and the truncation error in one block" do
    src_dir = File.tempname("name-warn-register-truncate")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.builtin.debug:
              msg: hello
            register: reginfo
          - name: "{{ 'pre-' ~ reginfo.missing_field ~ '-post' }}"
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    # Live-verified vs 2.19.11 (c25 probe): both errors originate at the
    # name itself, so they share one block.
    text.must_include("[WARNING]: Encountered 2 template errors.\nerror 1 - object of type 'dict' has no attribute 'missing_field'\nerror 2 - template potentially truncated\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:9:13\n\n7         msg: hello\n8       register: reginfo\n9     - name: \"{{ 'pre-' ~ reginfo.missing_field ~ '-post' }}\"\n              ^ column 13\n\n")
    text.must_include("TASK [<< error 1 - object of type 'dict' has no attribute 'missing_field' >><< error 2 - template potentially truncated >>]")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "keeps a two-level single-expression chain pointing at the failing definition" do
    src_dir = File.tempname("name-warn-chain-two-level")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          badvar: "{{ midvar }}"
          midvar: "{{ undef_x }}"
        tasks:
          - name: "{{ badvar }}"
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    # Live-verified vs 2.19.11 (p8 probe): the origin is the DEFINITION
    # whose value failed to render (midvar's), one error, no truncation.
    text.must_include("[WARNING]: Encountered 1 template error.\nerror 1 - 'undef_x' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:7:13\n\n5   vars:\n6     badvar: \"{{ midvar }}\"\n7     midvar: \"{{ undef_x }}\"\n              ^ column 13\n\n")
    text.must_include("TASK [<< error 1 - 'undef_x' is undefined >>]")
    text.wont_include("template potentially truncated")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "treats a handler name chaining through a failing play var as unusable" do
    src_dir = File.tempname("name-warn-handler-chain")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          badvar: "{{ undefined_deep }}"
        tasks:
          - ansible.builtin.debug:
              msg: trigger
            changed_when: true
            notify: myhandler
        handlers:
          - name: "{{ 'pre-' ~ badvar ~ '-post' }}"
            ansible.builtin.debug:
              msg: handled
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    # Live-verified vs 2.19.11 (c20 probe): the chained play var's
    # failure surfaces as real's unusable-handler warning with the
    # INNERMOST error named, then the not-found abort.
    text.must_include("Handler '{{ 'pre-' ~ badvar ~ '-post' }}' is unusable because it has no listen topics and the name could not be templated (host-specific variables are not supported in handler names). The error: 'undefined_deep' is undefined")
    text.must_include("[ERROR]: The requested handler 'myhandler' was not found in either the main handlers list nor in the listening handlers list")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "keeps a marker-aware filter argument failure inline with no truncation" do
    src_dir = File.tempname("name-warn-default-filter")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: "T {{ x | default(y) }}"
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    # Live-verified vs 2.19.11 (q1/q6 probes): a failure consumed by a
    # filter's argument ('y' undefined inside default(y)) replaces the
    # span with its error marker inline and adds NO "template potentially
    # truncated" error.
    text.must_include("[WARNING]: Encountered 1 template error.\nerror 1 - 'y' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:4:13\n\n2   gather_facts: false\n3   tasks:\n4     - name: \"T {{ x | default(y) }}\"\n              ^ column 13\n\n")
    text.must_include("TASK [T << error 1 - 'y' is undefined >>]")
    text.wont_include("template potentially truncated")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "keeps an attribute-miss failure inline with no truncation" do
    src_dir = File.tempname("name-warn-attr-miss")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          d: {}
        tasks:
          - name: "T {{ d.missing }}"
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    # Live-verified vs 2.19.11 (q11 probe): a plain attribute miss is one
    # inline error at the name's own site - no truncation, later spans
    # still evaluate.
    text.must_include("[WARNING]: Encountered 1 template error.\nerror 1 - object of type 'dict' has no attribute 'missing'\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:6:13\n\n4     d: {}\n5   tasks:\n6     - name: \"T {{ d.missing }}\"\n              ^ column 13\n\n")
    text.wont_include("template potentially truncated")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "points a nested dict var's failure at the leaf value's definition" do
    src_dir = File.tempname("name-warn-nested-dict")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          n:
            a: "{{ nosuch }}"
        tasks:
          - name: "T {{ n.a }}"
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    # Live-verified vs 2.19.11 (q3/q10/q16 probes): the error is the
    # LEAF's ('nosuch' at the a: value's own position), not the name's.
    text.must_include("[WARNING]: Encountered 1 template error.\nerror 1 - 'nosuch' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:5:10\n\n3   vars:\n4     n:\n5       a: \"{{ nosuch }}\"\n           ^ column 10\n\n")
    text.must_include("TASK [T << error 1 - 'nosuch' is undefined >>]")
    text.wont_include("template potentially truncated")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "splits a dotted-leaf error from the truncation error when combined by an operator" do
    src_dir = File.tempname("name-warn-leaf-operator")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          n:
            a: "{{ nosuch }}"
        tasks:
          - name: "T {{ n.a ~ 'x' }}"
            ansible.builtin.debug:
              msg: hi
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    # Live-verified vs 2.19.11 (q18 probe): the leaf's error keeps its own
    # defining site, then the operator-combined span aborts with the
    # truncation error at the name's own site - two separate blocks.
    text.must_include("[WARNING]: Encountered 1 template error.\nerror 1 - 'nosuch' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:5:10\n\n")
    text.must_include("[WARNING]: Encountered 1 template error.\nerror 2 - template potentially truncated\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:7:13\n\n")
    text.must_include("TASK [T << error 1 - 'nosuch' is undefined >><< error 2 - template potentially truncated >>]")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "prints the loop item failure chain with the value's defining origin" do
    src_dir = File.tempname("name-warn-loop-chain")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          v: "{{ nosuch }}"
        tasks:
          - name: "T {{ item }}"
            ansible.builtin.debug:
              msg: hi
            loop:
              - "{{ v }}"
              - ok
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)

    text = output.to_s
    # Live-verified vs 2.19.11: the loop item's templating failure prints
    # "Task failed." at the task's name key with the failing value's own
    # defining site as the caused-by Origin - never the action-level
    # "Action failed." chain.
    text.must_include("[ERROR]: Task failed: 'nosuch' is undefined\n\nTask failed.\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:6:7\n\n4     v: \"{{ nosuch }}\"\n5   tasks:\n6     - name: \"T {{ item }}\"\n        ^ column 7\n\n<<< caused by >>>\n\n'nosuch' is undefined\nOrigin: #{File.expand_path(File.join(src_dir, "pb.yml"))}:4:8\n\n2   gather_facts: false\n3   vars:\n4     v: \"{{ nosuch }}\"\n         ^ column 8\n\n")
    text.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"Task failed: 'nosuch' is undefined\"}")
    text.includes?("Action failed.").must_equal false
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end
end

# Single-operand span failures (attribute/subscript/undefined) in a task
# name are INLINE markers and the render CONTINUES - no "template
# potentially truncated" error (real 2.19.11 probes A/B/D/F/G/H 2026-10-10,
# found via kieranajp.ansible_beanstalkd_exporter round 5410000 whose
# `Set beanstalkd_exporter version to {{ ... }}` name gained a spurious
# truncation marker). Truncation stays for failing MULTI-PART spans
# (concat) - the c03/c21/E pins above.
describe "single-operand name-span failures do not truncate" do
  it "renders one inline marker for an attribute error and keeps later literal text" do
    src_dir = File.tempname("name-span-notrunc")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML
      - hosts: localhost
        gather_facts: false
        connection: local
        vars:
          d: {}
        tasks:
          - name: "A {{ d.json }}"
            command: /bin/true
          - name: "D {{ d.json }} extra"
            command: /bin/true
      YAML
    )
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)
    text = output.to_s
    text.must_include("TASK [A << error 1 - object of type 'dict' has no attribute 'json' >>]")
    text.must_include("TASK [D << error 1 - object of type 'dict' has no attribute 'json' >> extra]")
    text.wont_include("template potentially truncated")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end
end

# Issue #419 (andrewrothstein.openjdk): a name-referenced variable whose
# own value carries `{% if %}` tags renders as its own SEGMENTED marker
# run - ansible keeps the partial output up to the failing tag, appends
# the failure's error marker plus one "template potentially truncated"
# marker, and reports both in one warning block whose Origin points at
# the value's DEFINING site (the role vars file), not at the task.
describe "block-tag variable values in the name marker render (issue #419)" do
  it "keeps a failing block-tag value's partial output and truncates at the failing tag" do
    src_dir = File.tempname("name-warn-blocktag")
    Dir.mkdir_p(File.join(src_dir, "roles", "bt", "tasks"))
    Dir.mkdir_p(File.join(src_dir, "roles", "bt", "defaults"))
    Dir.mkdir_p(File.join(src_dir, "roles", "bt", "vars"))
    File.write(File.join(src_dir, "roles", "bt", "vars", "main.yml"), <<-YAML)
      ---
      sub_dir: '{{ parent }}/openjdk'
      sub: '{{ sub_dir }}/{% if ver.major | int > 8 %}jdk-{{ ver.major }}.{{ ver.minor }}.{{ ver.patch }}+{{ ver.b }}{% if app == "jre" %}-jre{% endif %}{% else %}jdk{{ ver.major }}u{{ ver.minor }}-b{{ ver.b }}{% endif %}'
      YAML
    File.write(File.join(src_dir, "roles", "bt", "defaults", "main.yml"), <<-YAML)
      ---
      parent: /var/tmp/krikri-name-blocktag
      ver:
        major: 16
        minor: 0
        patch: 1
        b: 9
      YAML
    File.write(File.join(src_dir, "roles", "bt", "tasks", "main.yml"), <<-YAML)
      ---
      - name: looking for install subdir at {{ sub }}...
        ansible.builtin.debug:
          msg: hi
      YAML
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        roles:
          - bt
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)
    text = output.to_s
    vars_main = File.expand_path(File.join(src_dir, "roles", "bt", "vars", "main.yml"))

    # The taken branch's content survives up to the failing nested tag,
    # then both markers inline; the name's own trailing literal survives.
    text.must_include("TASK [bt : looking for install subdir at /var/tmp/krikri-name-blocktag/openjdk/jdk-16.0.1+9<< error 1 - 'app' is undefined >><< error 2 - template potentially truncated >>...]")
    # One block, both errors, at the defining site's value token (col 6 =
    # the quote after `sub: `).
    text.must_include("[WARNING]: Encountered 2 template errors.")
    text.must_include("error 1 - 'app' is undefined\nerror 2 - template potentially truncated\nOrigin: #{vars_main}:3:6")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end

  it "keeps the collapsed single marker for a construct the segmented renderer cannot decide" do
    src_dir = File.tempname("name-warn-blocktag-bail")
    Dir.mkdir_p(File.join(src_dir, "roles", "bt2", "tasks"))
    Dir.mkdir_p(File.join(src_dir, "roles", "bt2", "vars"))
    File.write(File.join(src_dir, "roles", "bt2", "vars", "main.yml"), <<-YAML)
      ---
      looped: '{% for x in items %}{{ x }}{% endfor %}'
      YAML
    File.write(File.join(src_dir, "roles", "bt2", "tasks", "main.yml"), <<-YAML)
      ---
      - name: L {{ looped }}
        ansible.builtin.debug:
          msg: hi
      YAML
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        roles:
          - bt2
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)
    text = output.to_s
    text.must_include("TASK [bt2 : L << error 1 - ")
    text.must_include("[WARNING]: Encountered 1 template error.")
    text.wont_include("template potentially truncated")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end
end

# Issue #2225 (andrewrothstein.docker_cli_plugin): Jinja's whitespace-control
# markers are not part of a tag - `{%- if x -%}` trims the template whitespace
# outside that side of it, and `{{- y }}` is a bare reference like any other.
# Left in the value, the `-` hid the tag's keyword from the segmented
# renderer, which then collapsed the whole value to a single marker: the rest
# of its output and every error nested in it vanished, and the surviving
# errors renumbered (real printed 6 template errors numbered arch_map 1, name
# 2, mirror 3, ver 4, name 5, ver 6; krikri printed 5 starting at mirror).
describe "whitespace-control tags in a nested template value (issue #2225)" do
  it "renders past the tag and numbers the nested context's error first" do
    src_dir = File.tempname("name-warn-ws-control")
    Dir.mkdir_p(File.join(src_dir, "roles", "bt3", "tasks"))
    Dir.mkdir_p(File.join(src_dir, "roles", "bt3", "vars"))
    Dir.mkdir_p(File.join(src_dir, "roles", "bt3", "defaults"))
    File.write(File.join(src_dir, "roles", "bt3", "vars", "main.yml"), <<-YAML)
      ---
      plat: '{{ os }}-{{ amap["x"] }}'
      exe: >-
        {{ nm }}-
        {%- if vd %}v{{ vr }}.{%- endif -%}
        {{- plat }}
      YAML
    File.write(File.join(src_dir, "roles", "bt3", "defaults", "main.yml"), <<-YAML)
      ---
      os: linux
      vd: false
      YAML
    File.write(File.join(src_dir, "roles", "bt3", "tasks", "main.yml"), <<-YAML)
      ---
      - name: B {{ exe }}
        ansible.builtin.debug:
          msg: hi
      YAML
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        roles:
          - bt3
      YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)
    text = output.to_s
    vars_main = File.expand_path(File.join(src_dir, "roles", "bt3", "vars", "main.yml"))

    # The untaken branch is gone, the whitespace-control tags leave no
    # trace of their own newlines/spaces, and the nested value's own error
    # numbers before the enclosing value's.
    text.must_include("TASK [bt3 : B << error 2 - 'nm' is undefined >>-linux-<< error 1 - 'amap' is undefined >>]")
    text.must_include("error 1 - 'amap' is undefined\nOrigin: #{vars_main}:2:7")
    text.must_include("error 2 - 'nm' is undefined\nOrigin: #{vars_main}:3:6")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end
end

# Issue #2220 (RedHatOfficial.rhel7_cis): YAML folds a task `name:` written
# across more than one physical line into a single space-joined value, and
# real ansible Origins such a name's template-error warning at the name
# VALUE's own line either way - the opening quote of a quoted scalar, the
# first character of a plain one (issue #2220).
describe "folded multi-line task names keep their template-error Origin" do
  it "Origins a quoted folded name at its opening quote and a plain one at its first character" do
    src_dir = File.tempname("name-warn-folded")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: 'Quoted folded name for {{ pam_file_path }} with
              different control'
            ansible.builtin.debug:
              msg: one
          - name: Plain folded name present
              in {{ pam_file_path }}
            ansible.builtin.debug:
              msg: two
      YAML
    )

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: output, error: output, chdir: src_dir)
    text = output.to_s
    playbook = File.expand_path(File.join(src_dir, "pb.yml"))

    text.must_include("TASK [Quoted folded name for << error 1 - 'pam_file_path' is undefined >> with different control]")
    text.must_include("TASK [Plain folded name present in << error 1 - 'pam_file_path' is undefined >>]")
    text.scan("[WARNING]: Encountered 1 template error.").size.must_equal(2)
    text.must_include("Origin: #{playbook}:5:13")
    text.must_include("Origin: #{playbook}:9:13")
  ensure
    FileUtils.rm_rf(src_dir) if src_dir
  end
end
