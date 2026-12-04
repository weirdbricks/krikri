require "../minitest_helper"

# ansible builds the `vars` snapshot at the end of VariableManager.get_vars()
# and only afterwards lets PlayContext.update_vars() copy the RESOLVED
# connection into the task's variables. A connection that came from a
# play/task keyword, the -c default or the fallback user is therefore NOT in
# `vars` (nor in the hostvars view, which is the same get_vars() dict), even
# though `{{ ansible_connection }}` itself answers - krikri filled both,
# which is the extra `"ansible_connection": "ssh"` key buluma.debug's
# `debug: var: vars` printed (issue #2290). A variable layer that sets the
# same spelling itself IS in the snapshot, before and after.
private CONN_SNAPSHOT_ROOT     = File.expand_path("../..", __DIR__)
private CONN_SNAPSHOT_BINARY   = File.join(CONN_SNAPSHOT_ROOT, "bin", "krikri-playbook")
private CONN_SNAPSHOT_EXPLICIT = File.join(CONN_SNAPSHOT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_conn_snapshot_playbook(yaml : String, inventory : Array(String)) : {Process::Status, String}
  workdir = PluginSpecHelper.tmp_path("conn-snapshot")
  Dir.mkdir_p(workdir)
  playbook = File.join(workdir, "playbook.yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(
    CONN_SNAPSHOT_BINARY,
    inventory + [playbook],
    output: output, error: output,
    chdir: workdir)
  {status, output.to_s}
end

# `%s` is the host pattern, then the play's own keyword lines (indented for
# the play body).
private CONN_SNAPSHOT_PROBE = <<-YAML
  - hosts: %s
    gather_facts: false
    %s
    tasks:
      - name: probe the snapshot
        ansible.builtin.debug:
          msg: >-
            conn={{ ansible_connection }}
            in_vars={{ 'ansible_connection' in vars }}
            in_hostvars={{ 'ansible_connection' in hostvars[inventory_hostname] }}
            host_in_vars={{ 'ansible_host' in vars }}
            ssh_host_in_vars={{ 'ansible_ssh_host' in vars }}
            user_in_vars={{ 'ansible_user' in vars }}
            ssh_user_in_vars={{ 'ansible_ssh_user' in vars }}
  YAML

describe "connection magic vars in the vars snapshot" do
  it "leaves out a connection the -c default supplied" do
    status, output = run_conn_snapshot_playbook(
      CONN_SNAPSHOT_PROBE % {"probe", "connection: local"},
      ["-i", "probe,", "-c", "local"])
    status.success?.must_equal(true)
    # live-verified vs ansible-core 2.21.6: the same play under
    # `ansible-playbook -i probe, -c local` answers conn=local and False for
    # every membership test here.
    output.must_include(
      "\"msg\": \"conn=local in_vars=False in_hostvars=False host_in_vars=False " \
      "ssh_host_in_vars=False user_in_vars=False ssh_user_in_vars=False\"")
  end

  it "leaves out the legacy aliases a connection keyword synthesizes" do
    inventory = PluginSpecHelper.tmp_path("conn-snapshot-inv.ini")
    Dir.mkdir_p(File.dirname(inventory))
    File.write(inventory, <<-INI)
      [probe]
      probe ansible_host=127.0.0.1 ansible_python_interpreter=/usr/bin/python3
      INI
    status, output = run_conn_snapshot_playbook(
      CONN_SNAPSHOT_PROBE % {"probe", "connection: local\n  remote_user: root"},
      ["-i", inventory])
    status.success?.must_equal(true)
    # ansible_host is a real inventory variable here and stays; the
    # connection keyword and the remote_user: keyword are PlayContext state,
    # and the ansible_ssh_host/ansible_ssh_user aliases they feed are hidden
    # with them (live-verified vs 2.21.6).
    output.must_include(
      "\"msg\": \"conn=local in_vars=False in_hostvars=False host_in_vars=True " \
      "ssh_host_in_vars=False user_in_vars=False ssh_user_in_vars=False\"")
  end

  it "keeps a connection variable an inventory file sets" do
    status, output = run_conn_snapshot_playbook(
      CONN_SNAPSHOT_PROBE % {"localhost", "connection: local"},
      ["-i", CONN_SNAPSHOT_EXPLICIT])
    status.success?.must_equal(true)
    output.must_include(
      "\"msg\": \"conn=local in_vars=True in_hostvars=True host_in_vars=False " \
      "ssh_host_in_vars=False user_in_vars=False ssh_user_in_vars=False\"")
  end

  it "has the play-scoped magic vars in vars but not in the hostvars view" do
    # ansible's _get_magic_variables() only fills ansible_play_name and the
    # play host lists inside its `if play:` blocks, and HostVars.raw_get()
    # builds every hostvars entry from get_vars(host=host,
    # include_hostvars=False) with no play. buluma.debug's
    # `debug: var: vars` printed real's `vars.hostvars.<host>` without any of
    # them while krikri's carried all five (issue #2290). The play-independent
    # forks/verbosity/check-mode magic vars ARE in the entry.
    status, output = run_conn_snapshot_playbook(<<-YAML, ["-i", "localhost,", "-c", "local"])
      - hosts: localhost
        gather_facts: false
        connection: local
        tasks:
          - name: probe the play-scoped magic vars
            ansible.builtin.debug:
              msg: >-
                name={{ 'ansible_play_name' in vars }}/{{ 'ansible_play_name' in hostvars[inventory_hostname] }}
                hosts={{ 'ansible_play_hosts' in vars }}/{{ 'ansible_play_hosts' in hostvars[inventory_hostname] }}
                hosts_all={{ 'ansible_play_hosts_all' in hostvars[inventory_hostname] }}
                batch={{ 'ansible_play_batch' in hostvars[inventory_hostname] }}
                play_hosts={{ 'play_hosts' in hostvars[inventory_hostname] }}
                forks={{ 'ansible_forks' in hostvars[inventory_hostname] }}
      YAML
    status.success?.must_equal(true)
    # live-verified vs ansible-core 2.21.6.
    output.must_include(
      "\"msg\": \"name=True/False hosts=True/False hosts_all=False " \
      "batch=False play_hosts=False forks=True\"")
  end
end
