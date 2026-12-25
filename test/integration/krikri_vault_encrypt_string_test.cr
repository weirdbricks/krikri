require "file_utils"
require "../minitest_helper"

# krikri-vault encrypt_string against ansible-vault 2.21.6: the stdin and
# prompt choice, --name pairing, the stderr delimiters, the output shape and
# the exit codes. The expected text was captured from the real ansible-vault
# with a fixed password file. The ciphertext is random, so the specs check
# its shape and decrypt it with krikri's own view instead of pinning hex.
private ECS_PROJECT_ROOT = File.expand_path("../..", __DIR__)
private ECS_VAULT        = File.join(ECS_PROJECT_ROOT, "bin", "krikri-vault")

raise "bin/krikri-vault missing - run ./build.sh first" unless File.exists?(ECS_VAULT)

# A scratch directory holding the password file pass.txt.
private def ecs_dir : String
  dir = PluginSpecHelper.tmp_path("krikri-vault-ecs-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  File.write(File.join(dir, "pass.txt"), "pw-ecs\n")
  dir
end

# Runs krikri-vault in *dir* with *input* on stdin; returns {exit code, stdout, stderr}.
private def ecs_run(dir : String, args : Array(String), input : String = "") : {Int32, String, String}
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(ECS_VAULT, args, input: IO::Memory.new(input), output: stdout, error: stderr, chdir: dir)
  {status.exit_code, stdout.to_s, stderr.to_s}
end

# The vault text of one !vault block: the lines under its header, unindented.
private def ecs_vault_text(block : String) : String
  block.lines[1..].map(&.lstrip).join("\n") + "\n"
end

# Decrypts the vault text of *block* with krikri's view and returns the plaintext.
private def ecs_view_block(dir : String, block : String) : String
  File.write(File.join(dir, "block.vault"), ecs_vault_text(block))
  code, output, _ = ecs_run(dir, ["view", "--vault-password-file", "pass.txt", "block.vault"])
  code.must_equal(0)
  output
end

describe "krikri-vault encrypt_string" do
  it "writes a bare !vault block for one string with no --name" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "hello"])
    code.must_equal(0)
    err.must_equal("")
    output.must_match(/\A!vault \|\n          \$ANSIBLE_VAULT;1\.1;AES256\n(          [0-9a-f]+\n)+\z/)
    ecs_view_block(dir, output).must_equal("hello\n")
  end

  it "names each value with -n and writes the delimiters on stderr for several" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "-n", "a", "hello", "world"])
    code.must_equal(0)
    err.must_equal([
      "The number of --name options do not match the number of args.\n",
      "The last named variable will be \"a\". The rest will not have names.\n",
      "# The encrypted version of variable (\"a\", the string #1 from the command line args).\n",
      "# The encrypted version of the string #2 from the command line args.)\n",
    ].join)
    output.lines.select(&.ends_with?("!vault |")).must_equal(["a: !vault |", "!vault |"])
    output.ends_with?("\n").must_equal(true)
  end

  it "pairs repeated --name options with the values in order" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "-n", "a", "--name", "b", "x", "y", "z"])
    code.must_equal(0)
    err.must_equal([
      "The number of --name options do not match the number of args.\n",
      "The last named variable will be \"b\". The rest will not have names.\n",
      "# The encrypted version of variable (\"a\", the string #1 from the command line args).\n",
      "# The encrypted version of variable (\"b\", the string #2 from the command line args).\n",
      "# The encrypted version of the string #3 from the command line args.)\n",
    ].join)
    output.lines.select(&.ends_with?("!vault |")).must_equal(["a: !vault |", "b: !vault |", "!vault |"])
  end

  it "takes the short -n with its value attached, with or without =" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "-nfoo", "hi"])
    code.must_equal(0)
    err.must_equal("")
    output.lines.first.must_equal("foo: !vault |")

    code, output, _ = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "-n=bar", "hi"])
    code.must_equal(0)
    output.lines.first.must_equal("bar: !vault |")
  end

  it "reads stdin verbatim, newline and all, under --stdin-name" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "--stdin-name", "s"], "abc\n")
    code.must_equal(0)
    err.must_equal("")
    output.lines.first.must_equal("s: !vault |")
    ecs_view_block(dir, output).must_equal("abc\n")
  end

  it "reads stdin when no string is given, as a bare block" do
    dir = ecs_dir
    code, output, _ = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt"], "abc")
    code.must_equal(0)
    output.lines.first.must_equal("!vault |")
    ecs_view_block(dir, output).must_equal("abc\n")
  end

  it "puts a '-' argument's stdin block first and names the rest of the arguments" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "-n", "q", "-", "hello"], "from stdin\n")
    code.must_equal(0)
    err.must_equal([
      "# The encrypted version of the string #1 from stdin.)\n",
      "# The encrypted version of variable (\"q\", the string #2 from the command line args).\n",
    ].join)
    output.lines.select(&.ends_with?("!vault |")).must_equal(["!vault |", "q: !vault |"])
  end

  it "refuses an empty stdin with exit 5" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt"], "")
    code.must_equal(5)
    output.must_equal("")
    err.must_equal("[ERROR]: stdin was empty, not encrypting\n")
  end

  it "refuses an empty argument with exit 5" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", ""])
    code.must_equal(5)
    output.must_equal("")
    err.must_equal("[ERROR]: The plaintext provided from the command line args was empty, not encrypting\n")
  end

  it "refuses --prompt together with reading stdin, before asking for a password" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "-p", "-"], "x\n")
    code.must_equal(5)
    output.must_equal("")
    err.must_equal("[ERROR]: The --prompt option is not supported if also reading input from stdin\n")
  end

  it "asks for a name and a hidden string with -p, reading both from a pipe" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "-p"], "nm\nsec\n")
    code.must_equal(0)
    # getpass cannot hide input on a pipe; the prompt and the echo warning
    # go to stderr. Python's own GetPassWarning lines are not reproduced.
    err.must_equal("Warning: Password input may be echoed.\nString to encrypt (hidden): \n")
    output.starts_with?("Variable name (enter for no name): nm: !vault |\n").must_equal(true)
  end

  it "shows the prompts on stdout with --show-input and gives a bare block for an empty name" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "-p", "--show-input"], "\nsec\n")
    code.must_equal(0)
    err.must_equal("")
    output.starts_with?("Variable name (enter for no name): String to encrypt:!vault |\n").must_equal(true)
  end

  it "refuses an empty prompted string with exit 5" do
    dir = ecs_dir
    code, _, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "-p"], "\n\n")
    code.must_equal(5)
    err.must_include("[ERROR]: The plaintext provided from the prompt was empty, not encrypting\n")
  end

  it "ends a prompt that hits EOF as an unexpected exception with exit 250" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "-p", "--show-input"], "nm\n")
    code.must_equal(250)
    output.must_equal("Variable name (enter for no name): String to encrypt:")
    err.must_equal("[ERROR]: Unexpected Exception, this is probably a bug: EOF when reading a line\n")
  end

  it "writes the blocks to --output with mode 0600 and nothing to stdout" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "--output", "output.yml", "-n", "z", "hi"])
    code.must_equal(0)
    output.must_equal("")
    err.must_equal("")
    File.info(File.join(dir, "output.yml")).permissions.value.must_equal(0o600)
    File.read(File.join(dir, "output.yml")).lines.first.must_equal("z: !vault |")
  end

  it "refuses --output with more than one string" do
    dir = ecs_dir
    code, _, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "--output", "output.yml", "a", "b"])
    code.must_equal(5)
    err.must_equal("[ERROR]: At most one input file may be used with the --output option\n")
  end

  it "refuses stdin that is not UTF-8 with Python's decode error and exit 250" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "--stdin-name", "b"], "\xff\xfe")
    code.must_equal(250)
    output.must_equal("")
    err.must_equal("[ERROR]: Unexpected Exception, this is probably a bug: 'utf-8' codec can't decode byte 0xff in position 0: invalid start byte\n")
  end

  it "keeps CRLF in stdin as it was typed" do
    dir = ecs_dir
    code, output, _ = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "--stdin-name", "c"], "a\r\nb\r\n")
    code.must_equal(0)
    File.write(File.join(dir, "crlf.vault"), ecs_vault_text(output))
    code, plain, _ = ecs_run(dir, ["decrypt", "--vault-password-file", "pass.txt", "--output", "-", "crlf.vault"])
    code.must_equal(0)
    plain.must_equal("a\r\nb\r\n")
  end

  it "reads a negative number as a string to encrypt, not an option" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "-5"])
    code.must_equal(0)
    err.must_equal("")
    output.lines.first.must_equal("!vault |")
    ecs_view_block(dir, output).must_equal("-5\n")
  end

  it "treats an empty --name as no name" do
    dir = ecs_dir
    code, output, _ = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "-n", "", "hi"])
    code.must_equal(0)
    output.lines.first.must_equal("!vault |")
  end

  it "reports -n without a value as an argparse error with exit 2" do
    dir = ecs_dir
    code, output, err = ecs_run(dir, ["encrypt_string", "--vault-password-file", "pass.txt", "-n"])
    code.must_equal(2)
    output.must_equal("")
    err.must_include("krikri-vault encrypt_string: error: argument -n/--name: expected one argument\n")
  end
end
