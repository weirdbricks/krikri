require "file_utils"
require "../minitest_helper"
require "../../src/krikri/version"

# bin/krikri-vault is the ansible-vault counterpart: a hardlink of
# bin/krikri-playbook that runs Krikri::VaultCli when exec'd under that name.
# These specs drive the compiled binary. None of them calls a real
# ansible-vault (CI may not have one): every round trip is checked against
# the plaintext and the $ANSIBLE_VAULT header, not against ansible's output.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private VAULT        = File.join(PROJECT_ROOT, "bin", "krikri-vault")
private PLAYBOOK     = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private PASSWORD     = "vault-pw-3531"

raise "bin/krikri-vault missing - run ./build.sh first" unless File.exists?(VAULT)

# A scratch directory holding pass.txt, the password file every spec uses.
private def fresh_dir : String
  dir = PluginSpecHelper.tmp_path("krikri-vault-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  File.write(File.join(dir, "pass.txt"), "#{PASSWORD}\n")
  dir
end

# Runs *binary* with *args* in *dir*; returns {exit code, stdout, stderr}.
private def run_in(dir : String, binary : String, args : Array(String)) : {Int32, String, String}
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(binary, args, input: IO::Memory.new, output: stdout, error: stderr, chdir: dir)
  {status.exit_code, stdout.to_s, stderr.to_s}
end

describe "krikri-vault binary" do
  it "encrypts, views and decrypts a file round trip" do
    dir = fresh_dir
    secrets = File.join(dir, "secrets.yml")
    File.write(secrets, "secret_val: abc123\n")

    code, out, _ = run_in(dir, VAULT, ["encrypt", "--vault-password-file", "pass.txt", "secrets.yml"])
    code.must_equal(0)
    out.wont_include("Encryption successful")
    File.read(secrets).must_match(/\A\$ANSIBLE_VAULT;1\.1;AES256\n/)

    code, out, _ = run_in(dir, VAULT, ["view", "--vault-password-file", "pass.txt", "secrets.yml"])
    code.must_equal(0)
    out.must_include("secret_val: abc123")

    code, out, _ = run_in(dir, VAULT, ["decrypt", "--vault-password-file", "pass.txt", "secrets.yml"])
    code.must_equal(0)
    out.wont_include("Decryption successful")
    File.read(secrets).must_equal("secret_val: abc123\n")
  end

  it "encrypt_string prints a !vault block that view decrypts" do
    dir = fresh_dir
    code, out, _ = run_in(dir, VAULT, ["encrypt_string", "--vault-password-file", "pass.txt", "--name", "db_password", "hunter2"])
    code.must_equal(0)
    out.must_match(/\Adb_password: !vault \|\n/)

    # The block's body lines are the vault text, indented under the key.
    body = out.lines[1..].map(&.strip).join("\n")
    File.write(File.join(dir, "inline.vault"), body + "\n")
    code, out, _ = run_in(dir, VAULT, ["view", "--vault-password-file", "pass.txt", "inline.vault"])
    code.must_equal(0)
    out.must_include("hunter2")
  end

  it "rekey re-encrypts a file so only the new password opens it" do
    dir = fresh_dir
    File.write(File.join(dir, "new.txt"), "new-pw-3531\n")
    File.write(File.join(dir, "secrets.yml"), "secret_val: abc123\n")
    run_in(dir, VAULT, ["encrypt", "--vault-password-file", "pass.txt", "secrets.yml"])

    code, _, err = run_in(dir, VAULT, ["rekey", "--vault-password-file", "pass.txt",
                                       "--new-vault-password-file", "new.txt", "secrets.yml"])
    code.must_equal(0)
    err.must_include("Rekey successful")

    code, out, _ = run_in(dir, VAULT, ["view", "--vault-password-file", "new.txt", "secrets.yml"])
    code.must_equal(0)
    out.must_include("secret_val: abc123")

    code, _, err = run_in(dir, VAULT, ["view", "--vault-password-file", "pass.txt", "secrets.yml"])
    code.must_equal(1)
    err.must_include("[ERROR]: Failed to view 'secrets.yml': Decryption failed")
  end

  it "--help and -h print the usage with exit 0" do
    dir = fresh_dir
    ["--help", "-h"].each do |flag|
      code, out, _ = run_in(dir, VAULT, [flag])
      code.must_equal(0)
      out.must_include("Usage: krikri-vault {create|decrypt|edit|view|encrypt|encrypt_string|rekey}")
    end
  end

  it "a subcommand's --help prints the usage with exit 0" do
    dir = fresh_dir
    code, out, _ = run_in(dir, VAULT, ["encrypt", "--help"])
    code.must_equal(0)
    out.must_include("Usage: krikri-vault {create|decrypt|edit|view|encrypt|encrypt_string|rekey}")
  end

  it "--version prints the krikri-vault version with exit 0" do
    dir = fresh_dir
    code, out, _ = run_in(dir, VAULT, ["--version"])
    code.must_equal(0)
    out.lines.first.must_equal("krikri-vault #{Krikri::VERSION}")
    out.must_include("Build:")
  end

  it "names krikri-vault in usage lines when run under that name" do
    dir = fresh_dir
    code, _, err = run_in(dir, VAULT, ["encrypt", "--vault-password-file"])
    code.must_equal(2)
    err.must_include("usage: krikri-vault encrypt [-h] [--vault-id VAULT_IDS] [-J |")
    err.must_include("krikri-vault encrypt: error: argument --vault-password-file/--vault-pass-file: expected one argument")
    err.wont_include("krikri-playbook")
  end

  it "keeps naming krikri-playbook vault in usage lines under the old name" do
    dir = fresh_dir
    code, _, err = run_in(dir, PLAYBOOK, ["vault", "encrypt", "--vault-password-file"])
    code.must_equal(2)
    err.must_include("usage: krikri-playbook vault encrypt [-h] [--vault-id VAULT_IDS] [-J |")
    err.must_include("krikri-playbook vault encrypt: error: argument --vault-password-file/--vault-pass-file: expected one argument")
    err.wont_include("krikri-vault")
  end

  it "rejects an unknown subcommand as an argparse invalid choice with exit 2" do
    dir = fresh_dir
    code, _, err = run_in(dir, VAULT, ["frobnicate"])
    code.must_equal(2)
    err.must_include("krikri-vault: error: argument action: invalid choice: 'frobnicate'")
  end

  it "rejects an unknown option with exit 2 and an argparse error" do
    dir = fresh_dir
    code, _, err = run_in(dir, VAULT, ["encrypt", "--bogus", "secrets.yml"])
    code.must_equal(2)
    err.must_include("krikri-vault: error: unrecognized arguments: --bogus\n")
    err.wont_include("Unhandled exception")
  end

  it "rejects a missing option value with exit 2 and an argparse error" do
    dir = fresh_dir
    code, _, err = run_in(dir, VAULT, ["view", "--vault-password-file"])
    code.must_equal(2)
    err.must_include("krikri-vault view: error: argument --vault-password-file/--vault-pass-file: expected one argument")
    err.wont_include("Unhandled exception")
  end

  it "does not offer --version under krikri-playbook vault" do
    dir = fresh_dir
    code, _, err = run_in(dir, PLAYBOOK, ["vault", "--version"])
    code.must_equal(2)
    err.must_include("krikri-playbook vault: error: argument action: invalid choice: '--version'")
  end
end

describe "krikri-playbook vault" do
  it "still encrypts and views a file" do
    dir = fresh_dir
    File.write(File.join(dir, "secrets.yml"), "secret_val: abc123\n")

    code, out, _ = run_in(dir, PLAYBOOK, ["vault", "encrypt", "--vault-password-file", "pass.txt", "secrets.yml"])
    code.must_equal(0)
    out.wont_include("Encryption successful")

    code, out, _ = run_in(dir, VAULT, ["view", "--vault-password-file", "pass.txt", "secrets.yml"])
    code.must_equal(0)
    out.must_include("secret_val: abc123")
  end
end
