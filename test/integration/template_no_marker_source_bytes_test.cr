require "../minitest_helper"

# Regression spec for issue #2353 (arillso.motd, check phase): a template
# source that holds no Jinja delimiter marker at all is never compiled by real
# ansible - its templating engine's is_possibly_template gate hands the string
# back object-for-object, so neither Jinja's CRLF-to-LF lexer normalization
# nor the trailing-newline convention reaches it. krikri rendered every source
# through its Jinja engine regardless, turning a CRLF body into an LF one: the
# dest then differed from the file a real run had written, and the --check
# re-run over that converged host reported `changed` where ansible reported
# `ok` (six of the role's eleven motd scripts are stock CRLF files with no
# template syntax).
private TEMPLATE_BINARY = File.expand_path("../../bin/krikri-playbook", __DIR__)
private TEMPLATE_INV    = File.expand_path("../fixtures/inventory-explicit-localhost.ini", __DIR__)
private NO_MARKER_CRLF  = "#!/bin/sh\r\n\r\nstamp=\"/var/lib/notifier/updates-available\"\r\n\r\n[ ! -r \"$stamp\" ] || cat \"$stamp\""

# The playbook under test: the role's own `template:` parameters with src/dest
# pointed into the spec's scratch tree (the role writes /etc/update-motd.d).
private def no_marker_playbook(dir : String) : String
  playbook = File.join(dir, "playbook.yml")
  File.write(playbook, <<-YAML)
    - name: no-marker source
      hosts: localhost
      gather_facts: false
      tasks:
        - name: render
          ansible.builtin.template:
            src: '{{ playbook_dir }}/motd.j2'
            dest: '{{ playbook_dir }}/motd'
            mode: '755'
    YAML
  playbook
end

private def run_no_marker_playbook(dir : String, playbook : String, flags : Array(String) = [] of String) : String
  output = IO::Memory.new
  status = Process.run(TEMPLATE_BINARY, ["-i", TEMPLATE_INV, playbook] + flags,
    output: output, error: output, chdir: dir)
  status.success?.must_equal(true)
  output.to_s
end

describe "template action plugin - a source with no template markers" do
  it "writes the source's CRLF bytes to the dest untouched" do
    dir = PluginSpecHelper.tmp_path("no-marker-crlf-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    src = File.join(dir, "motd.j2")
    File.write(src, NO_MARKER_CRLF)
    playbook = no_marker_playbook(dir)

    run_no_marker_playbook(dir, playbook)

    File.open(File.join(dir, "motd"), "rb", &.getb_to_end).must_equal(NO_MARKER_CRLF.to_slice)
  end

  it "reports ok on a --check rerun against the file a real run left behind" do
    dir = PluginSpecHelper.tmp_path("no-marker-check-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    src = File.join(dir, "motd.j2")
    File.write(src, NO_MARKER_CRLF)
    playbook = no_marker_playbook(dir)
    # A real run writes the source's bytes as they are, which is the state the
    # round's check phase re-runs on (arillso.motd's motd scripts come from the
    # distro package with their CRLF endings intact).
    dest = File.join(dir, "motd")
    File.write(dest, NO_MARKER_CRLF)
    File.chmod(dest, 0o755)

    output = run_no_marker_playbook(dir, playbook, ["--check"])

    output.must_include("ok: [localhost]")
    output.includes?("changed: [localhost]").must_equal(false,
      "an LF-normalized render made the converged CRLF dest read as changed")
  end
end
