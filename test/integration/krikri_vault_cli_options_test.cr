require "file_utils"
require "../minitest_helper"

# The krikri-vault command line against ansible-vault 2.21.6: option
# handling, the filter mode, and the messages and exit codes of
# ansible's VaultCLI. Every expected string here was captured from the real
# ansible-vault (a fixed password file, a fixed directory) and pinned; no
# spec calls ansible-vault itself. Output is checked on pipes, which is the
# non-terminal case the success lines depend on.
private VCLI_PROJECT_ROOT = File.expand_path("../..", __DIR__)
private VCLI_VAULT        = File.join(VCLI_PROJECT_ROOT, "bin", "krikri-vault")
private VCLI_PLAYBOOK     = File.join(VCLI_PROJECT_ROOT, "bin", "krikri-playbook")

raise "bin/krikri-vault missing - run ./build.sh first" unless File.exists?(VCLI_VAULT)

# A scratch directory with two password files, pass1 and pass2.
private def vcli_dir : String
  dir = PluginSpecHelper.tmp_path("krikri-vault-cli-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  File.write(File.join(dir, "pass1.txt"), "pw-one-cli\n")
  File.write(File.join(dir, "pass2.txt"), "pw-two-cli\n")
  dir
end

# The text of *lines*, one newline-terminated line each; "" is a blank line.
private def vcli_text(lines : Array(String)) : String
  lines.map { |line| "#{line}\n" }.join
end

# Runs *binary* with *args* in *dir*, feeding *input* on stdin; returns
# {exit code, stdout, stderr}.
private def vcli_run(dir : String, binary : String, args : Array(String), input : String = "",
                     env : Hash(String, String) = {} of String => String) : {Int32, String, String}
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(binary, args, input: IO::Memory.new(input), output: stdout, error: stderr, chdir: dir, env: env)
  {status.exit_code, stdout.to_s, stderr.to_s}
end

describe "krikri-vault option handling" do
  it "writes a 1.2 header for --vault-id and reads it back" do
    dir = vcli_dir
    File.write(File.join(dir, "secrets.yml"), "secret_val: abc123\n")

    code, _, _ = vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-id", "dev@pass1.txt", "secrets.yml"])
    code.must_equal(0)
    File.read(File.join(dir, "secrets.yml")).lines.first.must_equal("$ANSIBLE_VAULT;1.2;AES256;dev")

    code, out, _ = vcli_run(dir, VCLI_VAULT, ["view", "--vault-id", "dev@pass1.txt", "secrets.yml"])
    code.must_equal(0)
    out.must_equal("secret_val: abc123\n")
  end

  it "asks for --encrypt-vault-id when several ids could encrypt" do
    dir = vcli_dir
    File.write(File.join(dir, "f.yml"), "a: 1\n")
    code, _, err = vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-id", "dev@pass1.txt", "--vault-id", "prod@pass2.txt", "f.yml"])
    code.must_equal(5)
    err.must_equal("[ERROR]: The vault-ids dev,prod are available to encrypt. Specify the vault-id to encrypt with --encrypt-vault-id\n")
    File.read(File.join(dir, "f.yml")).must_equal("a: 1\n")
  end

  it "encrypts with the id --encrypt-vault-id names" do
    dir = vcli_dir
    File.write(File.join(dir, "f.yml"), "a: 1\n")
    code, _, _ = vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-id", "dev@pass1.txt", "--vault-id", "prod@pass2.txt",
                                            "--encrypt-vault-id", "prod", "f.yml"])
    code.must_equal(0)
    File.read(File.join(dir, "f.yml")).lines.first.must_equal("$ANSIBLE_VAULT;1.2;AES256;prod")
  end

  it "refuses an --encrypt-vault-id that matches no id" do
    dir = vcli_dir
    File.write(File.join(dir, "f.yml"), "a: 1\n")
    code, _, err = vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-id", "dev@pass1.txt", "--encrypt-vault-id", "nope", "f.yml"])
    code.must_equal(1)
    err.must_equal("[ERROR]: Did not find a match for --encrypt-vault-id=nope in the known vault-ids ['dev']\n")
  end

  it "rejects a ';' in a vault id with exit 5" do
    dir = vcli_dir
    code, _, err = vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-id", "a;b@pass1.txt", "f.yml"])
    code.must_equal(5)
    err.must_equal("[ERROR]: 'a;b@pass1.txt' is not a valid vault id. The character ';' is not allowed in vault ids\n")
  end

  it "rejects --output with more than one file, before asking for a password" do
    dir = vcli_dir
    code, _, err = vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt", "--output", "x.yml", "a.yml", "b.yml"])
    code.must_equal(5)
    err.must_equal("[ERROR]: At most one input file may be used with the --output option\n")
  end

  it "rekeys to a new vault id with --new-vault-id and refuses it with --new-vault-password-file" do
    dir = vcli_dir
    File.write(File.join(dir, "s.yml"), "k: v\n")
    vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt", "s.yml"])

    code, _, err = vcli_run(dir, VCLI_VAULT, ["rekey", "--vault-password-file", "pass1.txt",
                                              "--new-vault-id", "new@pass2.txt", "s.yml"])
    code.must_equal(0)
    err.must_equal("Rekey successful\n")
    File.read(File.join(dir, "s.yml")).lines.first.must_equal("$ANSIBLE_VAULT;1.2;AES256;new")

    code, _, err = vcli_run(dir, VCLI_VAULT, ["rekey", "--vault-password-file", "pass2.txt",
                                              "--new-vault-password-file", "pass1.txt", "--new-vault-id", "x@pass1.txt", "s.yml"])
    code.must_equal(2)
    err.must_include("krikri-vault rekey: error: argument --new-vault-id: not allowed with argument --new-vault-password-file\n")
  end

  it "keeps the mode of a file that rekey rewrites" do
    dir = vcli_dir
    File.write(File.join(dir, "s.yml"), "k: v\n")
    vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt", "s.yml"])
    File.chmod(File.join(dir, "s.yml"), 0o640)

    code, _, _ = vcli_run(dir, VCLI_VAULT, ["rekey", "--vault-password-file", "pass1.txt",
                                            "--new-vault-password-file", "pass2.txt", "s.yml"])
    code.must_equal(0)
    (File.info(File.join(dir, "s.yml")).permissions.value & 0o777).must_equal(0o640)
  end

  it "reads the password from stdin with -J" do
    dir = vcli_dir
    File.write(File.join(dir, "s.yml"), "k: v\n")
    vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt", "s.yml"])

    code, out, _ = vcli_run(dir, VCLI_VAULT, ["view", "-J", "s.yml"], "pw-one-cli\n")
    code.must_equal(0)
    out.must_equal("k: v\n")
  end

  it "accepts --vault-pass-file, a repeated --vault-password-file and -vvv" do
    dir = vcli_dir
    File.write(File.join(dir, "s.yml"), "k: v\n")
    vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-pass-file", "pass1.txt", "s.yml"])

    code, out, _ = vcli_run(dir, VCLI_VAULT, ["view", "-vvv", "--vault-password-file", "pass2.txt",
                                              "--vault-password-file", "pass1.txt", "s.yml"])
    code.must_equal(0)
    out.must_equal("k: v\n")
  end

  it "prints every file of view, in order" do
    dir = vcli_dir
    File.write(File.join(dir, "a.yml"), "a: 1\n")
    File.write(File.join(dir, "b.yml"), "b: 2\n")
    vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt", "a.yml", "b.yml"])

    code, out, _ = vcli_run(dir, VCLI_VAULT, ["view", "--vault-password-file", "pass1.txt", "a.yml", "b.yml"])
    code.must_equal(0)
    out.must_equal("a: 1\nb: 2\n")
  end

  it "stops view at the first file that fails" do
    dir = vcli_dir
    File.write(File.join(dir, "a.yml"), "a: 1\n")
    File.write(File.join(dir, "plain.yml"), "p: 1\n")
    vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt", "a.yml"])

    code, out, err = vcli_run(dir, VCLI_VAULT, ["view", "--vault-password-file", "pass1.txt", "a.yml", "plain.yml", "a.yml"])
    code.must_equal(1)
    out.must_equal("a: 1\n")
    err.must_equal(vcli_text([
      "[ERROR]: Failed to view 'plain.yml': Input is not vault encrypted data.",
      "",
      "Failed to view 'plain.yml'.",
      "",
      "<<< caused by >>>",
      "",
      "Input is not vault encrypted data.",
      "Origin: #{File.join(dir, "plain.yml")}",
      "",
    ]))
  end
end

describe "krikri-vault filter mode" do
  it "encrypts stdin to stdout when no file is given" do
    dir = vcli_dir
    code, out, err = vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt"], "hi there\n")
    code.must_equal(0)
    out.lines.first.must_equal("$ANSIBLE_VAULT;1.1;AES256")
    err.must_equal("")
  end

  it "decrypts stdin back to stdout" do
    dir = vcli_dir
    _, ciphertext, _ = vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt"], "hi there\n")
    code, out, err = vcli_run(dir, VCLI_VAULT, ["decrypt", "--vault-password-file", "pass1.txt"], ciphertext)
    code.must_equal(0)
    out.must_equal("hi there\n")
    err.must_equal("")
  end

  it "keeps binary bytes through a stdin round trip" do
    dir = vcli_dir
    data = "x\0\xff\n"
    _, ciphertext, _ = vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt"], data)
    _, out, _ = vcli_run(dir, VCLI_VAULT, ["decrypt", "--vault-password-file", "pass1.txt"], ciphertext)
    out.must_equal(data)
  end

  it "writes --output - to stdout and creates no file named -" do
    dir = vcli_dir
    File.write(File.join(dir, "s.yml"), "k: v\n")
    code, out, err = vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt", "--output", "-", "s.yml"])
    code.must_equal(0)
    out.lines.first.must_equal("$ANSIBLE_VAULT;1.1;AES256")
    err.must_equal("")
    File.exists?(File.join(dir, "-")).must_equal(false)
    File.read(File.join(dir, "s.yml")).must_equal("k: v\n")
  end

  it "refuses to encrypt an already encrypted file, with no output on stdout" do
    dir = vcli_dir
    File.write(File.join(dir, "s.yml"), "k: v\n")
    vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt", "s.yml"])

    code, out, err = vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt", "s.yml"])
    code.must_equal(1)
    out.must_equal("")
    err.must_equal("[ERROR]: input is already encrypted\n")
  end

  it "names the data behind a stdin decryption error as ansible does" do
    dir = vcli_dir
    code, _, err = vcli_run(dir, VCLI_VAULT, ["decrypt", "--vault-password-file", "pass1.txt"], "hi\n")
    code.must_equal(1)
    err.must_equal(vcli_text([
      "[ERROR]: Failed to decrypt '-': Input is not vault encrypted data.",
      "",
      "Failed to decrypt '-'.",
      "",
      "<<< caused by >>>",
      "",
      "Input is not vault encrypted data.",
      "Origin: <stdin>",
      "",
      "b'hi\\n'",
      "",
    ]))
  end

  it "prints no success line when stdout is not a terminal" do
    dir = vcli_dir
    File.write(File.join(dir, "s.yml"), "k: v\n")
    _, _, err = vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt", "s.yml"])
    err.must_equal("")
    _, _, err = vcli_run(dir, VCLI_VAULT, ["decrypt", "--vault-password-file", "pass1.txt", "s.yml"])
    err.must_equal("")
  end

  it "follows a symlink for an in-place encrypt and leaves the link in place" do
    dir = vcli_dir
    File.write(File.join(dir, "target.yml"), "k: v\n")
    File.symlink(File.join(dir, "target.yml"), File.join(dir, "link.yml"))

    code, _, _ = vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt", "link.yml"])
    code.must_equal(0)
    File.symlink?(File.join(dir, "link.yml")).must_equal(true)
    File.read(File.join(dir, "target.yml")).lines.first.must_equal("$ANSIBLE_VAULT;1.1;AES256")
  end
end

describe "krikri-vault messages and exit codes" do
  it "reports a missing file in one line with exit 1" do
    dir = vcli_dir
    code, _, err = vcli_run(dir, VCLI_VAULT, ["view", "--vault-password-file", "pass1.txt", "nope.yml"])
    code.must_equal(1)
    err.must_equal("[ERROR]: Unable to read source file (#{File.join(dir, "nope.yml")}): [Errno 2] No such file or directory: '#{File.join(dir, "nope.yml")}'\n")
  end

  it "reports a wrong password with ansible's two-level message" do
    dir = vcli_dir
    File.write(File.join(dir, "s.yml"), "k: v\n")
    vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt", "s.yml"])

    code, out, err = vcli_run(dir, VCLI_VAULT, ["decrypt", "--vault-password-file", "pass2.txt", "s.yml"])
    code.must_equal(1)
    out.must_equal("")
    path = File.join(dir, "s.yml")
    err.must_equal(vcli_text([
      "[ERROR]: Failed to decrypt '#{path}': Decryption failed (no vault secrets were found that could decrypt).",
      "",
      "Failed to decrypt '#{path}'.",
      "",
      "<<< caused by >>>",
      "",
      "Decryption failed (no vault secrets were found that could decrypt).",
      "Origin: #{path}",
      "",
    ]))
  end

  it "reports a missing subcommand as an argparse error with exit 2" do
    dir = vcli_dir
    code, out, err = vcli_run(dir, VCLI_VAULT, [] of String)
    code.must_equal(2)
    out.must_equal("")
    err.must_include("krikri-vault: error: the following arguments are required: action\n")
  end

  it "reports an unknown subcommand as an invalid choice with exit 2" do
    dir = vcli_dir
    code, _, err = vcli_run(dir, VCLI_VAULT, ["frobnicate"])
    code.must_equal(2)
    err.must_include("krikri-vault: error: argument action: invalid choice: 'frobnicate' (choose from create, decrypt, edit, view, encrypt, encrypt_string, rekey)\n")
  end

  it "reports an unknown option as unrecognized with exit 2" do
    dir = vcli_dir
    code, _, err = vcli_run(dir, VCLI_VAULT, ["encrypt", "--bogus", "secrets.yml"])
    code.must_equal(2)
    err.must_include("krikri-vault: error: unrecognized arguments: --bogus\n")
    err.wont_include("Unhandled exception")
  end

  it "reports a value-less option with the subcommand's usage and exit 2" do
    dir = vcli_dir
    code, _, err = vcli_run(dir, VCLI_VAULT, ["view", "--vault-password-file"])
    code.must_equal(2)
    err.must_include("usage: krikri-vault view [-h] [--vault-id VAULT_IDS] [-J |\n")
    err.must_include("krikri-vault view: error: argument --vault-password-file/--vault-pass-file: expected one argument\n")
    err.wont_include("Unhandled exception")
  end

  it "rejects an option the subcommand does not take" do
    dir = vcli_dir
    code, _, err = vcli_run(dir, VCLI_VAULT, ["view", "--output", "x.yml", "s.yml"])
    code.must_equal(2)
    err.must_include("krikri-vault: error: unrecognized arguments: --output\n")
  end

  it "names krikri-playbook vault in argparse errors under the old name" do
    dir = vcli_dir
    code, _, err = vcli_run(dir, VCLI_PLAYBOOK, ["vault", "view", "--vault-password-file"])
    code.must_equal(2)
    err.must_include("krikri-playbook vault view: error: argument --vault-password-file/--vault-pass-file: expected one argument\n")
    err.wont_include("krikri-vault")
  end

  it "takes the encrypting id from ANSIBLE_VAULT_ENCRYPT_IDENTITY" do
    dir = vcli_dir
    File.write(File.join(dir, "f.yml"), "a: 1\n")
    code, _, _ = vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-id", "dev@pass1.txt", "--vault-id", "prod@pass2.txt", "f.yml"],
      env: {"ANSIBLE_VAULT_ENCRYPT_IDENTITY" => "prod"})
    code.must_equal(0)
    File.read(File.join(dir, "f.yml")).lines.first.must_equal("$ANSIBLE_VAULT;1.2;AES256;prod")
  end

  it "tries only the header's id when ANSIBLE_VAULT_ID_MATCH is on" do
    dir = vcli_dir
    File.write(File.join(dir, "f.yml"), "a: 1\n")
    vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-id", "dev@pass1.txt", "f.yml"])[0].must_equal(0)
    match = {"ANSIBLE_VAULT_ID_MATCH" => "1"}

    code, out, err = vcli_run(dir, VCLI_VAULT, ["view", "--vault-id", "other@pass1.txt", "f.yml"], env: match)
    code.must_equal(1)
    out.must_equal("")
    err.must_include("[ERROR]: Failed to view 'f.yml': Decryption failed (no vault secrets were found that could decrypt).")

    vcli_run(dir, VCLI_VAULT, ["view", "--vault-id", "dev@pass1.txt", "f.yml"], env: match)[0].must_equal(0)
  end

  it "rekeys to the new password file while ANSIBLE_VAULT_PASSWORD_FILE names the old one" do
    dir = vcli_dir
    File.write(File.join(dir, "f.yml"), "a: 1\n")
    configured = {"ANSIBLE_VAULT_PASSWORD_FILE" => "pass1.txt"}
    vcli_run(dir, VCLI_VAULT, ["encrypt", "f.yml"], env: configured)[0].must_equal(0)
    vcli_run(dir, VCLI_VAULT, ["rekey", "--new-vault-password-file", "pass2.txt", "f.yml"], env: configured)[0].must_equal(0)
    code, out, _ = vcli_run(dir, VCLI_VAULT, ["view", "--vault-password-file", "pass2.txt", "f.yml"])
    code.must_equal(0)
    out.must_equal("a: 1\n")
  end

  it "expands ~ in --output" do
    dir = vcli_dir
    File.write(File.join(dir, "f.yml"), "a: 1\n")
    code, _, _ = vcli_run(dir, VCLI_VAULT, ["encrypt", "--vault-password-file", "pass1.txt", "--output=~/o.yml", "f.yml"], env: {"HOME" => dir})
    code.must_equal(0)
    File.read(File.join(dir, "o.yml")).must_match(/\A\$ANSIBLE_VAULT;1\.1;AES256\n/)
  end
end
