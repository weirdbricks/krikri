require "../minitest_helper"
require "../../src/krikri/vault"
require "../../src/krikri/vault_cli"

# The option parser of `krikri-vault` and `krikri-playbook vault`, as
# ansible-vault's argparse reads the same command lines. Error exits (bad
# option, conflicting pair) end the process, so those are pinned by the
# binary specs in test/integration/krikri_vault_cli_options_test.cr.
describe "Krikri::VaultCli.parse_args" do
  it "keeps every --vault-id in the order given, in both spellings" do
    opts = Krikri::VaultCli.parse_args("encrypt", ["--vault-id=dev@a.txt", "--vault-id", "prod@b.txt"])
    opts.vault_ids.must_equal(["dev@a.txt", "prod@b.txt"])
  end

  it "keeps every --vault-password-file and treats --vault-pass-file as its alias" do
    opts = Krikri::VaultCli.parse_args("decrypt", ["--vault-password-file", "one", "--vault-pass-file=two"])
    opts.vault_password_files.must_equal(["one", "two"])
  end

  it "sets ask_vault_pass for -J and its long spellings" do
    %w(-J --ask-vault-password --ask-vault-pass).each do |flag|
      Krikri::VaultCli.parse_args("view", [flag]).ask_vault_pass?.must_equal(true)
    end
    Krikri::VaultCli.parse_args("view", ["x.yml"]).ask_vault_pass?.must_equal(false)
  end

  it "accepts -v, -vvv and --verbose without storing anything" do
    opts = Krikri::VaultCli.parse_args("view", ["-v", "-vvv", "--verbose", "x.yml"])
    opts.files.must_equal(["x.yml"])
  end

  it "reads a lone dash as a file name, the stdin of the filter mode" do
    Krikri::VaultCli.parse_args("encrypt", ["-"]).files.must_equal(["-"])
  end

  it "takes options among the file names and stops at --" do
    opts = Krikri::VaultCli.parse_args("encrypt", ["a.yml", "--output", "-", "--", "--odd.yml"])
    opts.files.must_equal(["a.yml", "--odd.yml"])
    opts.output_file.must_equal("-")
  end

  it "reads --encrypt-vault-id and --output only where the subcommand has them" do
    opts = Krikri::VaultCli.parse_args("encrypt", ["--encrypt-vault-id", "dev", "f.yml"])
    opts.encrypt_vault_id.must_equal("dev")
    opts.output_file.must_be_nil
  end

  it "reads the rekey options" do
    opts = Krikri::VaultCli.parse_args("rekey", ["--new-vault-id", "new@n.txt", "f.yml"])
    opts.new_vault_id.must_equal("new@n.txt")
    opts.new_vault_password_file.must_be_nil
  end
end

describe "Krikri::Vault.encrypt labelling" do
  it "writes the 1.2 header that names a non-default vault id" do
    ciphertext = Krikri::Vault.encrypt("hello\n", "pw", "dev")
    ciphertext.lines.first.must_equal("$ANSIBLE_VAULT;1.2;AES256;dev")
    Krikri::Vault.decrypt(ciphertext, "pw").must_equal("hello\n")
  end

  it "keeps the 1.1 header for the default id and when no id is given" do
    Krikri::Vault.encrypt("x", "pw", "default").lines.first.must_equal("$ANSIBLE_VAULT;1.1;AES256")
    Krikri::Vault.encrypt("x", "pw").lines.first.must_equal("$ANSIBLE_VAULT;1.1;AES256")
  end

  it "raises WrongPasswordError only for a password that does not verify" do
    ciphertext = Krikri::Vault.encrypt("secret", "right")
    assert_raises(Krikri::Vault::WrongPasswordError) { Krikri::Vault.decrypt(ciphertext, "wrong") }
  end
end
