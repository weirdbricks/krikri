require "../minitest_helper"
require "../../src/krikri/needle_lookup"

# ansible-core 2.19.11's controller-side relative-src lookups
# (live-verified in the krikri repo's output-parity sweep sweep10/000044 +
# 000047 and dedicated probe playbooks):
#
# - template's newline_sequence validation message carries REAL control
#   characters (the Python source literal "\n, \r or \r\n") and Ansible's
#   error pipeline strips the trailing " \r\n" - the displayed and fatal
#   text both end at "or". The failure is a bare AnsibleActionFail (no
#   exception context), so the [ERROR] block is the single COLLAPSED
#   segment - no "Task failed." middle, no "<<< caused by >>>".
# - a RELATIVE src that exists nowhere fails with
#   "Could not find or access '<src>'\nSearched in:\n\t..." - the
#   searched list is the task's search stack plus the playbook basedir
#   (two entries per path, templates/ first), and the " on the Ansible
#   Controller." tail lands after the LAST searched path. An absolute
#   src builds no list at all.
# - the same not-found text backs copy: (with the
#   "Unexpected AnsibleActionFail error: " prefix under -c local),
#   script: (no prefix, two-segment block) and unarchive: ("Task failed:
#   " prefix, collapsed block).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(yaml : String)
  playbook = File.tempname("needle-lookup", ".yml")
  File.write(playbook, yaml)
  playbook_dir = File.dirname(playbook)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s, playbook_dir}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "template controller-side src/newline_sequence parity" do
  it "fails a wrong newline_sequence with Ansible's control-character message" do
    status, output, _ = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: t newline
            template:
              src: /nonexistent/needle.j2
              dest: /tmp/needle-out.cfg
              newline_sequence: 15
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    # Ansible's bytes: literal LF after "one of: ", literal CR after ", "
    output.must_include("Task failed: newline_sequence needs to be one of: \n, \r or\nOrigin: ")
    output.must_include("{\"changed\": false, \"msg\": \"newline_sequence needs to be one of: \\n, \\r or\"}")
    # collapsed block: no caused-by chain for this failure class
    output.wont_include("<<< caused by >>>")
    output.wont_include("Task failed.")
  end

  it "reports Ansible's searched-paths list for a missing relative src" do
    status, output, dir = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: t rel miss
            template:
              src: 68
              dest: /tmp/needle-out.cfg
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    searched = "Searched in:\n\t#{dir}/templates/68\n\t#{dir}/68\n\t#{dir}/templates/68\n\t#{dir}/68 on the Ansible Controller."
    output.must_include(searched)
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"Could not find or access '68'\\nSearched in:")
    # the find_needle failure re-raises inside except: two-segment block
    output.must_include("<<< caused by >>>")
  end

  it "reports no searched-paths list for a missing absolute src" do
    status, output, _ = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: t abs miss
            template:
              src: /nonexistent/needle.j2
              dest: /tmp/needle-out.cfg
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("Could not find or access '/nonexistent/needle.j2' on the Ansible Controller.")
    output.wont_include("Searched in:")
  end
end

describe "copy/script/unarchive controller-side src miss parity" do
  it "gives copy's local-connection miss the Unexpected-prefix searched list" do
    status, output, dir = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: c rel miss
            copy:
              src: missing_file.txt
              dest: /tmp/needle-out.cfg
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("Unexpected AnsibleActionFail error: Could not find or access 'missing_file.txt'\nSearched in:\n\t#{dir}/files/missing_file.txt\n\t#{dir}/missing_file.txt\n\t#{dir}/files/missing_file.txt\n\t#{dir}/missing_file.txt on the Ansible Controller.")
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"Unexpected AnsibleActionFail error: Could not find or access 'missing_file.txt'\\nSearched in:")
    # the chained AnsibleFileNotFound prints its own caused-by segment
    # carrying the remote_src advice (live-verified vs 2.21.6)
    output.must_include("\nTask failed: Unexpected AnsibleActionFail error.\nOrigin: ")
    output.must_include("\nIf you are using a module and expect the file to exist on the remote, see the remote_src option.\n")
  end

  it "fails a missing relative script src on the controller with Ansible's wording" do
    status, output, dir = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: s rel miss
            script:
              cmd: 68.sh
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("Task failed: Could not find or access '68.sh'\nSearched in:\n\t#{dir}/files/68.sh\n\t#{dir}/68.sh\n\t#{dir}/files/68.sh\n\t#{dir}/68.sh on the Ansible Controller.")
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"Could not find or access '68.sh'\\nSearched in:")
    output.must_include("<<< caused by >>>")
    output.wont_include("does not exist on the target")
  end

  it "ends script's not-found message at the Controller tail with no remote_src hint (issue #927)" do
    # ansible-core 2.21 moved the "If you are using a module ... see the
    # remote_src option" sentence out of AnsibleFileNotFound's message
    # into its help text, so neither the fatal msg nor the console
    # caused-by segment carries it anymore (live-verified vs 2.21.6,
    # krikri-playbook-generator playbook 000148-script-chaos).
    status, output, dir = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: s rel miss no hint
            script:
              cmd: 84
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "Could not find or access '84'\\nSearched in:\\n\\t#{dir}/files/84\\n\\t#{dir}/84\\n\\t#{dir}/files/84\\n\\t#{dir}/84 on the Ansible Controller."}))
    output.wont_include("remote_src option")
  end

  it "ends an absolute-src template miss at the Controller tail with no remote_src hint" do
    status, output, _ = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: t abs miss no hint
            template:
              src: /nonexistent/needle-hint.j2
              dest: /tmp/needle-out.cfg
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "Could not find or access '/nonexistent/needle-hint.j2' on the Ansible Controller."}))
    output.wont_include("remote_src option")
  end

  it "gives unarchive's miss the Task-failed prefixed searched list" do
    status, output, dir = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: u rel miss
            unarchive:
              src: 68.tar.gz
              dest: /tmp/needle-out
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_include("Task failed: Could not find or access '68.tar.gz'\nSearched in:\n\t#{dir}/files/68.tar.gz\n\t#{dir}/68.tar.gz\n\t#{dir}/files/68.tar.gz\n\t#{dir}/68.tar.gz on the Ansible Controller.")
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"Task failed: Could not find or access '68.tar.gz'\\nSearched in:")
    # the chained AnsibleFileNotFound splits out under caused-by with the
    # remote_src advice as its own paragraph (live-verified vs 2.21.6)
    output.must_include("\nTask failed.\nOrigin: ")
    output.must_include("\n<<< caused by >>>\n\nCould not find or access '68.tar.gz'\nSearched in:")
    output.must_include("\nIf you are using a module and expect the file to exist on the remote, see the remote_src option.\n")
  end
end

# copy's action-level wrapper is one shared contract (Krikri::NeedleLookup):
# the executor builds its controller-side src-miss msg with
# action_fail_message, and the display's caused-by chain and no_log block gate
# both ask action_fail_not_found about that same msg. Pinning the contract
# itself keeps a change at one call site from drifting from the others.
describe "NeedleLookup's copy action-level wrapper" do
  it "wraps an absolute src miss with no searched list" do
    msg = Krikri::NeedleLookup.action_fail_message("/nonexistent/ca.pem", [] of String)
    msg.must_equal("Unexpected AnsibleActionFail error: Could not find or access '/nonexistent/ca.pem' on the Ansible Controller.")
    Krikri::NeedleLookup.action_fail_not_found(msg).must_equal("Could not find or access '/nonexistent/ca.pem' on the Ansible Controller.")
  end

  it "keeps a relative src miss's searched list inside the wrapper" do
    candidates = ["/roles/x/files/missing.txt", "/pb/missing.txt"]
    msg = Krikri::NeedleLookup.action_fail_message("missing.txt", candidates)
    msg.must_equal("Unexpected AnsibleActionFail error: Could not find or access 'missing.txt'\nSearched in:\n\t/roles/x/files/missing.txt\n\t/pb/missing.txt on the Ansible Controller.")
    Krikri::NeedleLookup.action_fail_not_found(msg).must_equal("Could not find or access 'missing.txt'\nSearched in:\n\t/roles/x/files/missing.txt\n\t/pb/missing.txt on the Ansible Controller.")
  end

  it "rejects the not-found spellings belonging to the other actions" do
    Krikri::NeedleLookup.action_fail_not_found("Task failed: Could not find or access '/x' on the Ansible Controller.").must_be_nil
    Krikri::NeedleLookup.action_fail_not_found("Could not find or access '/x' on the Ansible Controller.").must_be_nil
    Krikri::NeedleLookup.action_fail_not_found("Task failed: Module failed: nope").must_be_nil
  end
end

# The one shared controller-side src lookup: unarchive's action plugin calls
# os.path.expanduser before _find_needle (so its miss reports the expanded
# path), while copy/template/script hand the loader the literal source and
# still unfrack it for the existence check (issue #3074).
describe "NeedleLookup controller-side resolution" do
  exclusive!

  it "expands ~ like os.path.expanduser: HOME first and unknown ~user literal" do
    home = PluginSpecHelper.tmp_path("needle-lookup-home-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(home)
    previous = ENV["HOME"]?
    ENV["HOME"] = home
    begin
      Krikri::NeedleLookup.expand_user("~").must_equal(home)
      Krikri::NeedleLookup.expand_user("~/Downloads/jdk-7u60-linux-x64.tar.gz").must_equal(
        File.join(home, "Downloads/jdk-7u60-linux-x64.tar.gz"))
      Krikri::NeedleLookup.expand_user("~krikri_no_such_user_3074/x").must_equal("~krikri_no_such_user_3074/x")
      Krikri::NeedleLookup.expand_user("plain/relative").must_equal("plain/relative")
    ensure
      previous ? (ENV["HOME"] = previous) : ENV.delete("HOME")
    end
  end

  it "reports unarchive's expanded ~ miss but copy's literal ~ miss" do
    home = PluginSpecHelper.tmp_path("needle-lookup-tilde-home-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(home)
    previous = ENV["HOME"]?
    ENV["HOME"] = home
    begin
      src = "~/Downloads/jdk-7u60-linux-x64.tar.gz"
      expanded = File.join(home, "Downloads/jdk-7u60-linux-x64.tar.gz")
      unarchive = Krikri::NeedleLookup.resolve([] of String, home, "files", src, expand_user: true)
      unarchive.src.must_equal(expanded)
      unarchive.resolved.must_be_nil
      unarchive.candidates.must_equal([] of String)
      Krikri::NeedleLookup.not_found_message(unarchive.src, unarchive.candidates).must_equal(
        "Could not find or access '#{expanded}' on the Ansible Controller.")
      copy = Krikri::NeedleLookup.resolve([] of String, home, "files", src)
      copy.src.must_equal(src)
      copy.resolved.must_be_nil
      copy.candidates.must_equal([] of String)
      Krikri::NeedleLookup.not_found_message(copy.src, copy.candidates).must_equal(
        "Could not find or access '#{src}' on the Ansible Controller.")
    ensure
      previous ? (ENV["HOME"] = previous) : ENV.delete("HOME")
    end
  end

  it "resolves an existing ~ file through unfrackpath for every action" do
    home = PluginSpecHelper.tmp_path("needle-lookup-tilde-found-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(File.join(home, "Downloads"))
    archive = File.join(home, "Downloads", "a.tar.gz")
    File.write(archive, "archive")
    previous = ENV["HOME"]?
    ENV["HOME"] = home
    begin
      copy = Krikri::NeedleLookup.resolve([] of String, home, "files", "~/Downloads/a.tar.gz")
      copy.resolved.must_equal(archive)
      unarchive = Krikri::NeedleLookup.resolve([] of String, home, "files", "~/Downloads/a.tar.gz", expand_user: true)
      unarchive.resolved.must_equal(archive)
    ensure
      previous ? (ENV["HOME"] = previous) : ENV.delete("HOME")
    end
  end
end
