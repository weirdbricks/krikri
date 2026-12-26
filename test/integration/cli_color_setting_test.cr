require "../minitest_helper"
require "file_utils"

# Issue #3564: ANSIBLE_NOCOLOR did not turn colour off on a terminal. Every
# expectation below is what ansible-core 2.21.6 did (ansible-playbook, ansible
# and ansible-vault, on a pty and through a pipe). Not a divergence-corpus case:
# the corpus replays without a terminal, and with force_color it compares exact
# escape sequences, where krikri places them differently from ansible.
#
# The terminal runs go through util-linux `script`, which gives the compiled
# binary a pty. All settings are passed to the child only.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private PLAYBOOK     = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private ADHOC        = File.join(PROJECT_ROOT, "bin", "krikri")
private VAULT        = File.join(PROJECT_ROOT, "bin", "krikri-vault")

raise "krikri binaries missing - run ./build.sh first" unless File.exists?(PLAYBOOK) && File.exists?(ADHOC) && File.exists?(VAULT)

private COMMANDS = {
  "playbook" => "#{PLAYBOOK} -i localhost, -c local pb.yml",
  "adhoc"    => "#{ADHOC} localhost -i localhost, -c local -m debug",
  "vault"    => "#{VAULT} view missing.yml --vault-password-file pass.txt",
}

# Whether *command* printed any SGR sequence, run with *env* and an
# ansible.cfg holding *cfg*, on a pty or with both streams captured.
private def colored?(command : String, env : Hash(String, String) = {} of String => String,
                     cfg : String = "", tty : Bool = true, redirect : String = "") : Bool
  dir = PluginSpecHelper.tmp_path("color-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  File.write(File.join(dir, "ansible.cfg"), "[defaults]\n#{cfg}\n")
  File.write(File.join(dir, "pass.txt"), "pw\n")
  File.write(File.join(dir, "pb.yml"), "- hosts: localhost\n  gather_facts: false\n  tasks:\n    - debug: {msg: hi}\n")

  child_env = Hash(String, String?){
    "ANSIBLE_CONFIG"      => File.join(dir, "ansible.cfg"),
    "ANSIBLE_NOCOLOR"     => nil,
    "NO_COLOR"            => nil,
    "ANSIBLE_FORCE_COLOR" => nil,
    "TERM"                => "xterm-256color",
  }
  env.each { |key, value| child_env[key] = value }

  output = IO::Memory.new
  full = "#{command} #{redirect}"
  if tty
    Process.run("script", ["-qec", full, "/dev/null"], env: child_env, output: output, error: output, chdir: dir)
  else
    Process.run("sh", ["-c", full], env: child_env, output: output, error: output, chdir: dir)
  end
  output.to_s.matches?(/\e\[[0-9;]*m/)
end

describe "CLI colour settings" do
  it "colours each CLI on a terminal only" do
    COMMANDS.each_value do |command|
      colored?(command).must_equal(true)
      colored?(command, tty: false).must_equal(false)
    end
  end

  it "turns colour off on a terminal with ANSIBLE_NOCOLOR, NO_COLOR or the ini" do
    COMMANDS.each_value do |command|
      colored?(command, {"ANSIBLE_NOCOLOR" => "1"}).must_equal(false)
      colored?(command, {"NO_COLOR" => "1"}).must_equal(false)
      colored?(command, cfg: "nocolor = true").must_equal(false)
    end
  end

  it "forces colour through a pipe, over every nocolor setting" do
    COMMANDS.each_value do |command|
      colored?(command, {"ANSIBLE_FORCE_COLOR" => "1", "ANSIBLE_NOCOLOR" => "1", "NO_COLOR" => "1"}, tty: false).must_equal(true)
      colored?(command, cfg: "force_color = true\nnocolor = true", tty: false).must_equal(true)
    end
  end

  it "parses the settings as ansible booleans" do
    command = COMMANDS["vault"]
    %w[true TRUE yes on t y].each { |value| colored?(command, {"ANSIBLE_NOCOLOR" => value}).must_equal(false) }
    ["0", "false", "no", "junk", ""].each { |value| colored?(command, {"ANSIBLE_NOCOLOR" => value}).must_equal(true) }
    # ansible does not unquote a boolean ini value.
    colored?(command, cfg: "nocolor = \"true\"").must_equal(true)
    colored?(command, cfg: "force_color =", tty: false).must_equal(false)
  end

  it "ranks NO_COLOR over ANSIBLE_NOCOLOR over the ini, empty values included" do
    command = COMMANDS["vault"]
    colored?(command, {"ANSIBLE_NOCOLOR" => "1", "NO_COLOR" => "0"}).must_equal(true)
    colored?(command, {"ANSIBLE_NOCOLOR" => "1", "NO_COLOR" => ""}).must_equal(true)
    colored?(command, {"ANSIBLE_NOCOLOR" => "0", "NO_COLOR" => "1"}).must_equal(false)
    colored?(command, {"NO_COLOR" => ""}, cfg: "nocolor = true").must_equal(true)
    colored?(command, {"ANSIBLE_NOCOLOR" => ""}, cfg: "nocolor = true").must_equal(true)
    colored?(command, {"ANSIBLE_NOCOLOR" => "1"}, cfg: "nocolor = false").must_equal(false)
    colored?(command, {"ANSIBLE_FORCE_COLOR" => "0"}, cfg: "force_color = true", tty: false).must_equal(false)
  end

  it "stays plain on a terminal curses has no colours for, unless forced" do
    command = COMMANDS["vault"]
    colored?(command, {"TERM" => "dumb"}).must_equal(false)
    colored?(command, {"TERM" => ""}).must_equal(false)
    colored?(command, {"TERM" => "dumb", "ANSIBLE_FORCE_COLOR" => "1"}).must_equal(true)
  end

  it "decides on stdout alone, also for errors on stderr" do
    colored?(COMMANDS["vault"], redirect: ">/dev/null").must_equal(false)
    colored?(COMMANDS["vault"], {"ANSIBLE_FORCE_COLOR" => "1"}, redirect: ">/dev/null").must_equal(true)
  end
end
