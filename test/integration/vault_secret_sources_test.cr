require "file_utils"
require "../minitest_helper"

# Where the vault password comes from (ansible-core 2.21.6's
# setup_vault_secrets and its FileVaultSecret / ScriptVaultSecret /
# ClientScriptVaultSecret classes): an executable password file is run, a
# "-client" script gets --vault-id, a failed secret is a [WARNING] and the
# run goes on while another secret loads, and ANSIBLE_VAULT_PASSWORD_FILE /
# ansible.cfg name a file the same way the command line does. Every expected
# text below is what real ansible-playbook printed for the same setup
# (captured, not written from krikri's output).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

# Encrypted with the password "pw" by ansible-vault (1.1, AES256).
private VAULTED_VARS = <<-VAULT
$ANSIBLE_VAULT;1.1;AES256
36376466336266376436653134353231613764393933633963643237383765636462363465373734
6364303265386532646133333137323338336133326463380a323464353138633533323261626562
33646365313335663336303533353831366439663766353639663939396136316162613933336334
3835633634626334390a626364663234363965313037653465323562353439636636616531663632
6634
VAULT

# A password file that is itself vault-encrypted (with the password "pw").
private VAULTED_PASSWORD = <<-VAULT
$ANSIBLE_VAULT;1.1;AES256
34633962393634303865653737666632333033613038363239616135383733643138363566623937
3935366264313663636265636332626265646634373232390a643464373533633266666564346237
30373266626262353966366166613531616534396365396433333538306134656661356563333930
6562666232303031610a383165666138306133646130643133373232623135313165633161393433
3965
VAULT

private PLAY = <<-YAML
- hosts: localhost
  connection: local
  gather_facts: false
  vars_files: [secrets.yml]
  tasks:
    - debug: msg="{{ a }}"
YAML

# Runs krikri-playbook in a fresh directory holding the play, the vaulted
# vars and the given files. Returns {exit code, stdout, stderr}.
private def run_sources(files : Hash(String, String), args : Array(String),
                        env : Hash(String, String) = {} of String => String,
                        executable : Array(String) = [] of String)
  dir = File.tempname("vault-sources")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "site.yml"), PLAY)
  File.write(File.join(dir, "secrets.yml"), VAULTED_VARS)
  File.write(File.join(dir, "inv.ini"), "localhost ansible_connection=local\n")
  files.each do |name, body|
    path = File.join(dir, name)
    Dir.mkdir_p(File.dirname(path))
    File.write(path, body)
    File.chmod(path, 0o755) if executable.includes?(name)
  end

  printed = IO::Memory.new
  err = IO::Memory.new
  # `timeout` bounds a hung password script or playbook; its exit status is
  # the child's own unless the bound fires (124).
  status = Process.run("timeout", ["120", BINARY, "-i", "inv.ini"] + args + ["site.yml"],
    env: env, input: IO::Memory.new(""), output: printed, error: err, chdir: dir)
  {status.exit_code, printed.to_s, err.to_s, dir}
ensure
  FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
end

describe "vault secret sources from files, scripts and configuration" do
  it "runs an executable password file and uses its stdout as the password" do
    code, printed, _, _ = run_sources({"pass.sh" => "#!/bin/sh\necho pw\n"}, ["--vault-password-file", "pass.sh"], executable: ["pass.sh"])
    code.must_equal(0)
    printed.must_include(%("msg": 1))
  end

  it "fails with ansible's script error when the password script exits non-zero" do
    script = "#!/bin/sh\necho boom >&2\nexit 3\n"
    code, _, err, dir = run_sources({"fail.sh" => script}, ["--vault-password-file", "fail.sh"], executable: ["fail.sh"])
    code.must_equal(1)
    path = File.join(dir, "fail.sh")
    err.must_include("[WARNING]: Error in vault password file loading (default): Vault password script #{path} returned non-zero (3): None")
    err.must_include("[ERROR]: Vault password script #{path} returned non-zero (3): None")
  end

  it "reports an empty script output as an invalid password from the script" do
    code, _, err, dir = run_sources({"empty.sh" => "#!/bin/sh\nexit 0\n"}, ["--vault-password-file", "empty.sh"], executable: ["empty.sh"])
    code.must_equal(1)
    err.must_include("[ERROR]: Invalid vault password was provided from script (#{File.join(dir, "empty.sh")})")
  end

  it "passes --vault-id to a -client script and reports its exit 2 with the captured stderr" do
    script = "#!/bin/sh\necho \"nope $*\" >&2\nexit 2\n"
    code, _, err, dir = run_sources({"x-client.sh" => script}, ["--vault-id", "dev@x-client.sh"], executable: ["x-client.sh"])
    code.must_equal(1)
    path = File.join(dir, "x-client.sh")
    err.must_include("[ERROR]: Vault password client script #{path} did not find a secret for vault-id=dev: b'nope --vault-id dev\\n'")
  end

  it "runs a -client script with its vault id and reads the password from it" do
    script = "#!/bin/sh\n[ \"$1\" = \"--vault-id\" ] && [ \"$2\" = \"dev\" ] && printf 'pw\\n\\n' && exit 0\nexit 2\n"
    code, printed, _, _ = run_sources({"good-client.sh" => script}, ["--vault-id", "dev@good-client.sh"], executable: ["good-client.sh"])
    code.must_equal(0)
    printed.must_include(%("msg": 1))
  end

  it "skips a missing password file with a warning when another secret loads" do
    code, printed, err, dir = run_sources({"pass.txt" => "pw\n"}, ["--vault-password-file", "nope.txt", "--vault-password-file", "pass.txt"])
    code.must_equal(0)
    printed.must_include(%("msg": 1))
    err.must_include("[WARNING]: Error getting vault password file (default): The vault password file #{File.join(dir, "nope.txt")} was not found")
    err.wont_include("[ERROR]")
  end

  it "reads ANSIBLE_VAULT_PASSWORD_FILE relative to the invocation directory" do
    code, printed, _, _ = run_sources({"pass.txt" => "pw\n"}, [] of String, env: {"ANSIBLE_VAULT_PASSWORD_FILE" => "pass.txt"})
    code.must_equal(0)
    printed.must_include(%("msg": 1))
  end

  it "resolves an ansible.cfg vault_password_file against the config file's directory" do
    cfg = "[defaults]\nvault_password_file = pass.txt\n"
    code, printed, _, _ = run_sources({"cfg/ansible.cfg" => cfg, "cfg/pass.txt" => "pw\n"}, [] of String,
      env: {"ANSIBLE_CONFIG" => "cfg/ansible.cfg"})
    code.must_equal(0)
    printed.must_include(%("msg": 1))
  end

  it "expands $VAR in an ansible.cfg vault_password_file" do
    cfg = "[defaults]\nvault_password_file = ${VAULT_SUB}/pass.txt\n"
    code, printed, _, _ = run_sources({"cfg/ansible.cfg" => cfg, "cfg/sub/pass.txt" => "pw\n"}, [] of String,
      env: {"ANSIBLE_CONFIG" => "cfg/ansible.cfg", "VAULT_SUB" => "sub"})
    code.must_equal(0)
    printed.must_include(%("msg": 1))
  end

  it "decrypts a password file that is vault-encrypted with an earlier --vault-id secret" do
    code, printed, _, _ = run_sources({"pass.txt" => "pw\n", "enc_pass.txt" => VAULTED_PASSWORD},
      ["--vault-id", "dev@pass.txt", "--vault-password-file", "enc_pass.txt"])
    code.must_equal(0)
    printed.must_include(%("msg": 1))
  end

  it "refuses -J together with --vault-password-file the way argparse does" do
    code, _, err, _ = run_sources({"pass.txt" => "pw\n"}, ["--vault-password-file", "pass.txt", "--ask-vault-pass"])
    code.must_equal(2)
    err.must_include("krikri-playbook: error: argument -J/--ask-vault-password/--ask-vault-pass: not allowed with argument --vault-password-file/--vault-pass-file")
  end

  it "reports a vault-encrypted password file with no secret loaded before it" do
    code, _, err, _ = run_sources({"enc_pass.txt" => VAULTED_PASSWORD}, ["--vault-password-file", "enc_pass.txt"])
    code.must_equal(1)
    err.must_include("[WARNING]: Error in vault password file loading (default): A vault password must be specified to decrypt data.")
    err.must_include("[ERROR]: A vault password must be specified to decrypt data.\nOrigin: <unknown>\n\n[...]\n\n")
  end

  it "expands ~ in a --vault-id source the way ansible's unfrackpath does" do
    code, printed, _, _ = run_sources({"home/tilde/pw" => "pw\n"}, ["--vault-id", "dev@~/tilde/pw"],
      env: {"HOME" => "home"})
    code.must_equal(0)
    printed.must_include(%("msg": 1))
  end

  it "expands ~ in --vault-password-file the way ansible does" do
    code, printed, _, _ = run_sources({"home/tilde/pw" => "pw\n"}, ["--vault-password-file=~/tilde/pw"],
      env: {"HOME" => "home"})
    code.must_equal(0)
    printed.must_include(%("msg": 1))
  end

  it "expands $VAR and ${VAR} in a --vault-id source, relative to the invocation directory" do
    code, printed, _, _ = run_sources({"vdir/pass.txt" => "pw\n"}, ["--vault-id", "dev@$VP/pass.txt", "--vault-id", "dev2@${VP}/pass.txt"],
      env: {"VP" => "vdir"})
    code.must_equal(0)
    printed.must_include(%("msg": 1))
  end

  it "leaves an undefined $VAR in a source verbatim, so the file is not found" do
    code, _, err, dir = run_sources({"pass.txt" => "pw\n"}, ["--vault-id", "dev@$NOPEVAR_ZZ/pass.txt"])
    code.must_equal(1)
    err.must_include("[ERROR]: The vault password file #{File.join(dir, "$NOPEVAR_ZZ", "pass.txt")} was not found")
  end

  it "resolves ANSIBLE_VAULT_IDENTITY_LIST sources against the invocation directory" do
    code, printed, _, _ = run_sources({"pass.txt" => "pw\n"}, [] of String,
      env: {"ANSIBLE_VAULT_IDENTITY_LIST" => "dev@pass.txt"})
    code.must_equal(0)
    printed.must_include(%("msg": 1))
  end

  it "resolves an ansible.cfg vault_identity_list source against the invocation directory, not the config file" do
    cfg = "[defaults]\nvault_identity_list = dev@pass.txt\n"
    code, _, err, dir = run_sources({"cfg/ansible.cfg" => cfg, "cfg/pass.txt" => "pw\n"}, [] of String,
      env: {"ANSIBLE_CONFIG" => "cfg/ansible.cfg"})
    code.must_equal(1)
    err.must_include("[ERROR]: The vault password file #{File.join(dir, "pass.txt")} was not found")
  end

  it "reads the password from @prompt with no label as the default identity, warning as '()'" do
    code, _, err, _ = run_sources({"pass.txt" => "pw\n"}, ["--vault-id", "@prompt"])
    code.must_equal(1)
    err.must_include("[WARNING]: Error in vault password prompt (): EOFError (ctrl-d) on prompt for (default)")
    err.must_include("[ERROR]: EOFError (ctrl-d) on prompt for (default)")
  end

  it "treats 'label@' as the empty source, which is the invocation directory" do
    code, _, err, dir = run_sources({"pass.txt" => "pw\n"}, ["--vault-id", "dev@"])
    code.must_equal(1)
    err.must_include("[ERROR]: The vault password file provided '#{dir}' can not be a directory")
  end

  it "splits a vault id at its first '@', so a second '@' stays in the source" do
    code, _, err, dir = run_sources({"pass.txt" => "pw\n"}, ["--vault-id", "dev@pass.txt@x"])
    code.must_equal(1)
    err.must_include("[ERROR]: The vault password file #{File.join(dir, "pass.txt@x")} was not found")
  end

  it "reports a password script killed by a signal with its negative return code" do
    code, _, err, dir = run_sources({"kill.sh" => "#!/bin/sh\nkill -9 $$\n"}, ["--vault-password-file", "kill.sh"], executable: ["kill.sh"])
    code.must_equal(1)
    err.must_include("[ERROR]: Vault password script #{File.join(dir, "kill.sh")} returned non-zero (-9): None")
  end

  it "reports a client script killed by a signal with its negative return code" do
    code, _, err, dir = run_sources({"kill-client.sh" => "#!/bin/sh\nkill -9 $$\n"}, ["--vault-id", "dev@kill-client.sh"], executable: ["kill-client.sh"])
    code.must_equal(1)
    err.must_include("[ERROR]: Vault password client script #{File.join(dir, "kill-client.sh")} returned non-zero (-9) when getting secret for vault-id=dev: b''")
  end
end
