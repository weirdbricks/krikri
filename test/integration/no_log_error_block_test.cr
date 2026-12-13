require "file_utils"
require "../minitest_helper"
require "../../src/krikri/plugin_helpers/python_lib_gate"

# Ansible prints its [ERROR]: Task failed: block for a failed no_log task
# too - with the raw, uncensored msg, before the censored fatal dump.
# no_log censors the RESULT, never the error summary, so this engine
# prints the block for every failed task and the specs below pin each
# distinct message shape: copy's fixed controller-side required-argument
# texts (issue #271), include_vars' generic refusal (issue #645), debconf's
# and cron's get_bin_path misses (issues #578, #1992), missing_required_lib
# and package_facts' and mysql's import gates (issues #557, #597, #2080),
# command/shell's non-zero exit (issue #623), fetch_file's download failure
# (issue #1863), copy's controller-side src miss and missing-parent texts
# (issues #2369, #644), user's missing group (issue #1024), the owner/group
# lookup failures (issue #1678), assert's fail_msg (issue #1131), a
# failed_when: raise, and podman_image's failed pull (issue #2414).
# Shapes live-verified against ansible-playbook 2.21.6, including the ones
# whose msg echoes a RENDERED value (a templated dest, group or fail_msg -
# real prints those rendered, so these specs assert it does).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(tasks : String) : String
  scratch = PluginSpecHelper.tmp_path("no-log-error-block")
  FileUtils.mkdir_p(scratch)
  run_playbook_in(scratch, tasks)
end

private def run_playbook_in(scratch : String, tasks : String) : String
  playbook = File.join(scratch, "play.yml")
  File.write(playbook, "- hosts: localhost\n  connection: local\n  gather_facts: false\n  tasks:\n" + tasks)
  output = IO::Memory.new
  Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, chdir: scratch)
  output.to_s
end

# The [ERROR] block must sit between the module's own noise (nothing for
# these failures) and the host's fatal line - ansible's callback emits it
# while rendering the result, before that fatal dump.
private def block_precedes_fatal?(output : String) : Bool
  block_at = output.index("[ERROR]: Task failed:")
  fatal_at = output.index("fatal: [localhost]: FAILED! => {\"censored\"")
  !!(block_at && fatal_at && block_at < fatal_at)
end

describe "failed no_log task's [ERROR] block" do
  it "prints the block above the censored fatal for copy with no src/content" do
    output = run_playbook(<<-YAML)
          - copy:
              dest: out-no-src
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Action failed: src (or content) is required")
    output.must_include(%(fatal: [localhost]: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
    output.must_include("...ignoring")
    block_precedes_fatal?(output).must_equal(true, output)
  end

  it "prints the block for copy's other fixed required-argument texts too" do
    output = run_playbook(<<-YAML)
          - copy:
              src: notes.txt
            no_log: true
            ignore_errors: true
          - copy:
              src: notes.txt
              content: hi
              dest: out-both
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Action failed: dest is required")
    output.must_include("[ERROR]: Task failed: Action failed: src and content are mutually exclusive")
    output.scan(%(fatal: [localhost]: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false})).size.must_equal(2)
  end

  # A failed_when: that raises is displayed from the CONDITIONAL's own
  # text, so a no_log task's block names the expression's verdict and never
  # the task's censored result (live-verified vs 2.21.6: the debug result's
  # msg is absent from the block even though the block prints).
  it "prints the block for a no_log failure the failed_when: verdict caused" do
    output = run_playbook(<<-YAML)
          - name: secret fail
            ansible.builtin.debug:
              msg: DANGER_SENTINEL
            failed_when: true
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Action failed: A 'failed_when' expression evaluated to 'True'.")
    output.must_include(%(fatal: [localhost]: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
    output.wont_include("DANGER_SENTINEL")
    block_precedes_fatal?(output).must_equal(true, output)
  end

  # A failed no_log include_vars: (issue #645) prints the block in real
  # ansible: its msg is the action's own fixed "unknown error" text, which
  # carries no task data - the missing file's path lives only in the
  # result's `message` key, which never reaches the block - so real shows
  # the generic block over the censored fatal and the path stays hidden.
  it "prints the block above the censored fatal for a no_log include_vars file miss" do
    output = run_playbook(<<-YAML)
          - include_vars:
              file: no-such-vars-file.yml
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Action failed: Unknown error.")
    output.must_include(%(fatal: [localhost]: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
    block_precedes_fatal?(output).must_equal(true, output)
    output.must_include("...ignoring")
    output.wont_include("no-such-vars-file.yml")
    output.wont_include("Could not find or access")
  end

  # debconf's vtype: password read-back fails on get_bin_path when
  # debconf-get-selections is absent (issue #578): real prints the block
  # before the censored per-item lines, once for the identical items
  # (ErrorBlock dedups them like real's own display dedup does). The
  # plugin shells to the real debconf tools, so a shim PATH holding
  # debconf-show but not debconf-get-selections puts the task on that
  # miss deterministically - the dev box may carry the real
  # debconf-utils and would mask it.
  it "prints the block above the censored loop-item lines for debconf's get_bin_path miss" do
    shim = PluginSpecHelper.tmp_path("debconf-no-log-block-shim")
    FileUtils.mkdir_p(shim)
    File.write(File.join(shim, "debconf-show"), "#!/bin/sh\nprintf '%s\\n' \"spec.pkg/roothost: seeded\"\n")
    File.chmod(File.join(shim, "debconf-show"), 0o755)

    output = run_playbook(<<-YAML)
          - name: seed password
            debconf:
              name: spec.pkg
              question: spec.pkg/roothost
              vtype: password
              value: SECRET_SENTINEL
            no_log: true
            loop:
              - item-a
              - item-b
            environment:
              PATH: #{shim}
    YAML

    block = "[ERROR]: Task failed: Module failed: Failed to find required executable \"debconf-get-selections\" in paths: "
    output.must_include(block)
    output.scan(block).size.must_equal(1)
    output.must_include("Origin: ")
    block_at = output.index(block)
    censored_at = output.index("(item=(censored due to no_log))")
    if block_at && censored_at
      (block_at < censored_at).must_equal(true, output)
    else
      flunk output
    end
    output.scan("(item=(censored due to no_log))").size.must_equal(2)
    output.wont_include("SECRET_SENTINEL")
    output.wont_include("item-a")
  end

  # missing_required_lib's import gate (issue #557, observed on
  # linux-system-roles.selinux's own library/selinux_modules_facts.py
  # without python3-libsemanage): real prints the [ERROR] block - whose
  # wording ansible composes from only the library name, the hostname
  # and the interpreter path - before the censored fatal line. The
  # scratch module reproduces that message shape directly (no
  # ansible-core import needed to exercise the display) and embeds
  # the interpreter it runs under at runtime, since the value real's
  # message carries is the invoking interpreter's sys.executable - so
  # py_module must run the module under the same discovery Ansible uses
  # for the path in the block to match the discovered one.
  it "prints the block above the censored fatal for a missing_required_lib failure" do
    scratch = PluginSpecHelper.tmp_path("no-log-missing-lib")
    FileUtils.mkdir_p(File.join(scratch, "library"))
    File.write(File.join(scratch, "library", "needs_lib.py"), <<-PYTHON)
      #!/usr/bin/python
      import json
      import socket
      import sys
      msg = ("Failed to import the required Python library (krikri_no_such_lib) on %s's Python %s. "
             "Please read the module documentation and install it in the appropriate location. "
             "If the required library is installed, but Ansible is using the wrong Python interpreter, "
             "please consult the documentation on ansible_python_interpreter") % (socket.gethostname(), sys.executable)
      print(json.dumps({"changed": False, "failed": True, "msg": msg}))
      PYTHON

    output = run_playbook_in(scratch, <<-YAML)
          - needs_lib:
            no_log: true
            ignore_errors: true
      YAML

    block = "[ERROR]: Task failed: Module failed: Failed to import the required Python library (krikri_no_such_lib)"
    output.must_include(block)
    block_precedes_fatal?(output).must_equal(true, output)
    interp = output.match(/Failed to import the required Python library \(krikri_no_such_lib\) on \S+'s Python (\S+)\./).try(&.[1])
    flunk output if interp.nil?
    interp.must_equal(Krikri.discovered_target_python)
    output.scan("[ERROR]: Task failed:").size.must_equal(1)
  end

  # package_facts's not-detectable failure (issue #597, observed on
  # ovirt.engine-setup's no_log pre_install_checks.yml on a dpkg-only
  # host): real prints the [ERROR] block - whose wording ansible composes
  # from only the requested manager list - before the censored fatal
  # line. Like the rpm-less package_facts spec above, "rpm" is safe to
  # force here because this suite's hosts are dpkg-based; skip when the
  # host carries an `rpm` binary, since the manager is then usable
  # (ansible-core 2.21.6's rpm manager is a CLIMgr, issue #1724).
  it "prints the block above the censored fatal for a no_log package_facts failure" do
    skip "rpm binary on this host's PATH" unless Process.find_executable("rpm").nil?

    output = run_playbook(<<-YAML)
          - package_facts:
              manager: rpm
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Module failed: Could not detect a supported package manager from the following list: ['rpm'], or the required Python library is not installed. Check warnings for details.")
    output.must_include(%(fatal: [localhost]: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
    block_precedes_fatal?(output).must_equal(true, output)
  end

  # mysql_* modules' driver-import gate (issue #2080, robertdebock.mysql's
  # no_log "List databases" under --check): module_utils/mysql.py fails
  # before any connection with this fixed text, so real prints the block
  # above the censored fatal line. The gate probes the task's own
  # interpreter for PyMySQL/MySQLdb; the shim keeps site-packages off (and
  # clears PYTHONPATH), so the failure does not depend on what this host
  # has installed.
  it "prints the block above the censored fatal for mysql's missing driver gate" do
    scratch = PluginSpecHelper.tmp_path("no-log-mysql-driver")
    FileUtils.mkdir_p(scratch)
    File.write(File.join(scratch, "python3"), "#!/bin/sh\nunset PYTHONPATH\nexec python3 -S \"$@\"\n")
    File.chmod(File.join(scratch, "python3"), 0o755)

    output = run_playbook_in(scratch, <<-YAML)
          - name: List databases
            ansible.mysql.mysql_info:
              login_unix_socket: /run/mysqld/mysqld.sock
              login_user: root
              login_password: root
              filter: databases
            register: mysql_info
            no_log: true
            vars:
              ansible_python_interpreter: ./python3
    YAML

    output.must_include("[ERROR]: Task failed: Module failed: A MySQL module is required: for Python 2.7 either PyMySQL, or MySQL-python, or for Python 3.X mysqlclient or PyMySQL. Consider setting ansible_python_interpreter to use the intended Python version.")
    block_precedes_fatal?(output).must_equal(true, output)
    output.must_include(%(fatal: [localhost]: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
  end

  # The shim path behind the gate (issue #557 on a target WITHOUT
  # ansible-core): py_module runs the raw module script against the
  # shim bundle its probe triggers, and a module that imports
  # missing_required_lib beside AnsibleModule died at that import while
  # the shim lacked the helper - no result JSON, only the censored
  # fatal. A playbook-dir module_utils/ file makes the controller stage
  # the bundle UNCONDITIONALLY (the role-module_utils dispatch), so the
  # shim shadows this dev box's own ansible-core deterministically
  # instead of depending on the probe's import failing; the bundle sits
  # in the module's own temp work dir (py_module copies the script
  # there), which is sys.path[0] - writing it into the playbook scratch
  # dir would never be on the module's sys.path.
  it "prints the block above the censored fatal for a missing_required_lib failure through the basic.py shim" do
    scratch = PluginSpecHelper.tmp_path("no-log-shim-missing-lib")
    FileUtils.mkdir_p(File.join(scratch, "library"))
    FileUtils.mkdir_p(File.join(scratch, "module_utils"))
    File.write(File.join(scratch, "module_utils", "krikri_stage_trigger.py"), "# staged so py_module writes the shim bundle unconditionally\n")
    File.write(File.join(scratch, "library", "needs_shim_lib.py"), <<-PYTHON)
      #!/usr/bin/python
      from ansible.module_utils.basic import AnsibleModule, missing_required_lib
      try:
          import krikri_no_such_lib
          has_lib = True
      except ImportError:
          has_lib = False
      if not has_lib:
          module = AnsibleModule(argument_spec={})
          module.fail_json(msg=missing_required_lib("python3-libsemanage"), exception="Traceback (most recent call last):\\n  File \\"x.py\\", line 1\\nModuleNotFoundError: No module named 'semanage'")
      PYTHON

    output = run_playbook_in(scratch, <<-YAML)
          - needs_shim_lib:
            no_log: true
            ignore_errors: true
      YAML

    block = "[ERROR]: Task failed: Module failed: Failed to import the required Python library (python3-libsemanage)"
    output.must_include(block)
    block_precedes_fatal?(output).must_equal(true, output)
    interp = output.match(/Failed to import the required Python library \(python3-libsemanage\) on \S+'s Python (\S+)\./).try(&.[1])
    flunk output if interp.nil?
    interp.must_equal(Krikri.discovered_target_python)
    output.wont_include("MODULE FAILURE")
    # Real ansible drops a module's own exception key from the controller
    # result (issue #557) - the traceback must not trail the [ERROR] block.
    output.wont_include("Traceback (most recent call last)")
  end

  # command/shell's non-zero exit (issue #623): the wording is ansible's
  # own fixed command-action text, naming none of the task's data, and
  # the command's stdout/stderr are never part of the block - so it
  # prints like real's does, before the censored fatal line (live-verified
  # against 2.19 for both command and shell).
  it "prints the block above the censored fatal for a no_log shell non-zero exit" do
    output = run_playbook(<<-YAML)
          - ansible.builtin.shell:
              cmd: echo SECRET_CMD_SENTINEL >&2; exit 1
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Module failed: The command exited with a non-zero return code.")
    block_precedes_fatal?(output).must_equal(true, output)
    output.must_include(%(fatal: [localhost]: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": true}))
    output.must_include("...ignoring")
    output.wont_include("SECRET_CMD_SENTINEL")
  end

  it "prints the block above the censored fatal for a no_log command non-zero exit" do
    output = run_playbook(<<-YAML)
          - ansible.builtin.command:
              cmd: sh -c 'echo SECRET_CMD_SENTINEL >&2; exit 1'
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Module failed: The command exited with a non-zero return code.")
    block_precedes_fatal?(output).must_equal(true, output)
    output.must_include(%(fatal: [localhost]: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": true}))
    output.must_include("...ignoring")
    output.wont_include("SECRET_CMD_SENTINEL")
  end

  # fetch_file's download failure (issue #1863, drew1kun.dnscrypt's no_log
  # unarchive of a GitHub release asset): real prints the block with urls.py's
  # "Failure downloading <url>, <detail>" wording above the censored
  # loop-item line - it is the only explanation of the failure the task
  # produces, so krikri prints it too. Port 1 is never listening, so the
  # exchange needs no server and its urllib wording is stable.
  it "prints the block above the censored loop-item lines for a no_log unarchive download failure" do
    scratch = PluginSpecHelper.tmp_path("no-log-unarchive-download")
    FileUtils.mkdir_p(scratch)
    url = "http://127.0.0.1:1/dnscrypt-proxy-linux_arm64-2.0.17.tar.gz"
    output = run_playbook_in(scratch, <<-YAML)
          - ansible.builtin.unarchive:
              remote_src: true
              src: "#{url}"
              dest: #{scratch}
            no_log: true
            with_items:
              - #{url}
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Module failed: Failure downloading #{url}, Request failed: <urlopen error [Errno 111] Connection refused>")
    output.must_include(%(failed: [localhost] (item=(censored due to no_log)) => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
    output.must_include("...ignoring")
    error_at = output.index("[ERROR]: Task failed:")
    item_at = output.index("failed: [localhost] (item=(censored due to no_log))")
    !!(error_at && item_at && error_at < item_at).must_equal(true, output)
  end

  # copy's missing-parent check (issue #644): real echoes the destination
  # directory in its block, literal or templated - the block is built from
  # the RENDERED dest, so the rendered parent directory is what appears
  # under the censored fatal line.
  it "prints the block above the censored fatal for a no_log copy with a literal dest whose parent is missing" do
    scratch = PluginSpecHelper.tmp_path("no-log-literal-missing-dest")
    FileUtils.mkdir_p(scratch)
    missing_parent = File.join(scratch, "no-such-parent")
    output = run_playbook_in(scratch, <<-YAML)
          - copy:
              content: hi
              dest: #{missing_parent}/out.txt
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Module failed: Destination directory #{missing_parent} does not exist")
    block_precedes_fatal?(output).must_equal(true, output)
    output.must_include(%(fatal: [localhost]: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
    output.must_include("...ignoring")
  end

  it "prints the block for a no_log copy whose dest is templated" do
    scratch = PluginSpecHelper.tmp_path("no-log-templated-missing-dest")
    FileUtils.mkdir_p(scratch)
    missing_parent = File.join(scratch, "no-such-parent")
    output = run_playbook_in(scratch, <<-YAML)
          - copy:
              content: hi
              dest: #{missing_parent}/{{ 'out.txt' }}
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Module failed: Destination directory #{missing_parent} does not exist")
    block_precedes_fatal?(output).must_equal(true, output)
    output.must_include(%(fatal: [localhost]: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
  end

  # user's group-existence check (issue #1024, observed on
  # laniakea.rstudio's no_log user task on Ubuntu, whose `groups: wheel`
  # names a group that does not exist there): real prints the block -
  # user.py's own "Group <g> does not exist" wording, echoing the group
  # name from the task's group:/groups: param - above the censored fatal
  # line (live-verified vs 2.21.6). The block is built from the RENDERED
  # group name, so a templated group: prints its rendered value too.
  it "prints the block above the censored fatal for a no_log user failing on a literal missing group" do
    output = run_playbook(<<-YAML)
          - name: Create rstudio user and set rstudio password
            user:
              name: krikri1024gateuser
              groups: krikri1024nosuchgroup
              state: present
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Module failed: Group krikri1024nosuchgroup does not exist")
    block_precedes_fatal?(output).must_equal(true, output)
    output.must_include(%(fatal: [localhost]: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
    output.must_include("...ignoring")
  end

  # The primary-group `group:` param fails with the same user.py wording.
  it "prints the block above the censored fatal for a no_log user failing on a literal missing primary group" do
    output = run_playbook(<<-YAML)
          - name: Create rstudio user in a missing primary group
            user:
              name: krikri1024gateuser
              group: krikri1024nosuchgroup
              state: present
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Module failed: Group krikri1024nosuchgroup does not exist")
    block_precedes_fatal?(output).must_equal(true, output)
    output.must_include(%(fatal: [localhost]: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
    output.must_include("...ignoring")
  end

  it "prints the block for a no_log user whose group is templated" do
    output = run_playbook(<<-YAML)
          - name: Create rstudio user and set rstudio password
            user:
              name: krikri1024gateuser
              groups: "{{ 'krikri1024nosuchgroup' }}"
              state: present
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Module failed: Group krikri1024nosuchgroup does not exist")
    block_precedes_fatal?(output).must_equal(true, output)
    output.must_include(%(fatal: [localhost]: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
    output.must_include("...ignoring")
  end

  # assert's failing fail_msg (issue #1131, ax-bzh.authentik's no_log
  # "Validate required variables" task): real prints the block - the
  # assert action's own "Action failed: <fail_msg>" wording - above the
  # censored fatal line (live-verified vs 2.21.6, including the default
  # "Assertion failed"). The block carries the RENDERED fail_msg, so a
  # templated one prints its rendered value - real's own behaviour.
  it "prints the block above the censored fatal for a no_log assert with a literal fail_msg" do
    output = run_playbook(<<-YAML)
          - name: Validate required variables
            ansible.builtin.assert:
              that:
                - krikri1131_var is defined
              fail_msg: "Required krikri1131 variables not set"
              quiet: true
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Action failed: Required krikri1131 variables not set")
    block_precedes_fatal?(output).must_equal(true, output)
    output.must_include(%(fatal: [localhost]: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
    output.must_include("...ignoring")
  end

  it "prints the block for a no_log assert failing with the default fail_msg" do
    output = run_playbook(<<-YAML)
          - name: assert with no fail_msg
            ansible.builtin.assert:
              that:
                - false
              quiet: true
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Action failed: Assertion failed")
    block_precedes_fatal?(output).must_equal(true, output)
    output.must_include("...ignoring")
  end

  it "prints the block for a no_log assert using the msg alias with a literal value" do
    output = run_playbook(<<-YAML)
          - name: assert with msg alias
            ansible.builtin.assert:
              that:
                - false
              msg: "krikri1131 alias message"
              quiet: true
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Action failed: krikri1131 alias message")
    block_precedes_fatal?(output).must_equal(true, output)
  end

  it "prints the block for a no_log assert whose fail_msg is templated" do
    output = run_playbook(<<-YAML)
          - name: assert with templated fail_msg
            ansible.builtin.assert:
              that:
                - false
              fail_msg: "pw is {{ 'krikri1131secret' }}"
              quiet: true
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Action failed: pw is krikri1131secret")
    block_precedes_fatal?(output).must_equal(true, output)
    output.must_include(%(fatal: [localhost]: FAILED! => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
    output.must_include("...ignoring")
  end

  # cron's get_bin_path miss (issue #1992, yurihs.mariadb_backup's looped
  # no_log "Add cron entries"): cron.py's CronTab resolves `crontab` with
  # get_bin_path(required=True) before any read or write, and real prints the
  # block naming it above the censored per-item line. The plugin shells out to
  # the real crontab, so an empty shim as the module process's PATH puts the
  # task on that miss deterministically - the dev box carries /usr/bin/crontab
  # and would mask it. The list after `in paths:` is the MODULE process's PATH
  # (the shim plus the sbin dirs get_bin_path appends), which is what real
  # prints for the same task environment.
  it "prints the block above the censored loop-item lines for cron's get_bin_path miss" do
    shim = PluginSpecHelper.tmp_path("cron-no-log-block-shim")
    FileUtils.mkdir_p(shim)

    output = run_playbook(<<-YAML)
          - name: Add cron entries
            cron:
              name: "mariadb_backup - {{ item.name }}"
              minute: "0"
              job: "/usr/local/bin/mariadb_backup {{ item.name }}.conf"
            no_log: true
            loop:
              - name: default
            environment:
              PATH: #{shim}
    YAML

    searched = ([shim] + %w[/sbin /usr/sbin /usr/local/sbin].select { |dir| Dir.exists?(dir) }).join(':')
    block = %([ERROR]: Task failed: Module failed: Failed to find required executable "crontab" in paths: #{searched})
    output.must_include(block)
    output.must_include("Origin: ")
    block_at = output.index(block)
    censored_at = output.index("(item=(censored due to no_log))")
    if block_at && censored_at
      (block_at < censored_at).must_equal(true, output)
    else
      flunk output
    end
    output.wont_include("mariadb_backup")
  end

  # copy's controller-side src miss (issue #2369, githubixx.etcd's no_log
  # "Copy certificates"): the copy ACTION plugin resolves src on the
  # controller and raises AnsibleFileNotFound before any module result
  # exists, so the censoring no_log applies to a module result never reaches
  # this msg - real prints the block above every censored per-item line
  # (live-verified vs 2.21.6 for the role's templated absolute src and for a
  # relative one, whose block also carries the Searched-in list). Both
  # spellings go through NeedleLookup's one shape test, which the display's
  # caused-by chain reads too.
  it "prints copy's controller-side src-miss block above each censored item line" do
    scratch = PluginSpecHelper.tmp_path("no-log-copy-src-miss")
    FileUtils.mkdir_p(scratch)

    output = run_playbook_in(scratch, <<-YAML)
          - name: absolute src miss
            ansible.builtin.copy:
              src: "{{ playbook_dir }}/no-such-certs/{{ item }}"
              dest: "{{ playbook_dir }}/out/{{ item }}"
              mode: "0640"
            loop:
              - ca.pem
              - ca-key.pem
            no_log: '{{ ansible_verbosity < 3 }}'
            ignore_errors: true
          - name: relative src miss
            ansible.builtin.copy:
              src: "no-such-{{ item }}.txt"
              dest: "{{ playbook_dir }}/out/{{ item }}.txt"
            loop:
              - first
              - second
            no_log: true
            ignore_errors: true
      YAML

    absolute = "[ERROR]: Task failed: Unexpected AnsibleActionFail error: Could not find or access '#{scratch}/no-such-certs/"
    output.scan(absolute).size.must_equal(2)
    output.scan("(item=(censored due to no_log))").size.must_equal(4)
    output.scan("<<< caused by >>>").size.must_equal(4)
    output.must_include("[ERROR]: Task failed: Unexpected AnsibleActionFail error: Could not find or access 'no-such-first.txt'\nSearched in:")
    # Each block is the explanation of the censored line that follows it.
    first_block = output.index(absolute)
    first_censored = output.index("(item=(censored due to no_log))")
    if first_block && first_censored
      (first_block < first_censored).must_equal(true, output)
    else
      flunk output
    end
  end

  # podman_image's failed pull (issue #2414, ikke_t.grafana_podman ->
  # ikke_t.podman_container_systemd's no_log image task): the block's msg is
  # the module's own fail_json, echoing the image reference the loop item
  # carries, and real prints it above the censored per-item line. The tag
  # cannot exist, so the pull fails everywhere instead of depending on a
  # registry.
  it "prints the block above the censored loop-item line for a no_log podman_image pull failure" do
    reference = "quay.io/krikri-2414/no-such-image:krikri-2414-no-such-tag"
    output = run_playbook(<<-YAML)
          - name: running single container, ensure we have up to date container image
            containers.podman.podman_image:
              name: "{{ item.image }}"
              force: true
            loop:
              - image: #{reference}
            no_log: true
            ignore_errors: true
    YAML

    output.must_include("[ERROR]: Task failed: Module failed: Failed to pull image #{reference}")
    output.must_include(%(failed: [localhost] (item=(censored due to no_log)) => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
    output.must_include("...ignoring")
    error_at = output.index("[ERROR]: Task failed:")
    item_at = output.index("failed: [localhost] (item=(censored due to no_log))")
    !!(error_at && item_at && error_at < item_at).must_equal(true, output)
  end
end
