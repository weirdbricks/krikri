require "file_utils"
require "../minitest_helper"
require "../../src/krikri/vault_editor"

# `krikri-vault create` and `edit` against ansible-vault 2.21.6, driven by
# fake editor scripts. Expected messages, exit codes and headers were captured
# from the real tool and pinned; no spec calls it. Every run gets its own
# ANSIBLE_LOCAL_TEMP, which must be empty afterwards: what would be left
# there is the decrypted secret.
private VED_VAULT = File.join(File.expand_path("../..", __DIR__), "bin", "krikri-vault")

raise "bin/krikri-vault missing - run ./build.sh first" unless File.exists?(VED_VAULT)

private def ved_editor(dir : String, name : String, body : String) : String
  path = File.join(dir, name)
  File.write(path, "#!/bin/sh\n#{body}\n")
  File.chmod(path, 0o755)
  "./#{name}"
end

private def ved_dir : String
  dir = PluginSpecHelper.tmp_path("krikri-vault-ed-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(File.join(dir, "tmp"))
  File.write(File.join(dir, "pass.txt"), "pw-editor\n")
  File.write(File.join(dir, "wrong.txt"), "not-it\n")
  ved_editor(dir, "append", %(echo added >> "$1"))
  ved_editor(dir, "noop", ":")
  ved_editor(dir, "fail", "exit 3")
  dir
end

private def ved_env(dir : String, editor : String?) : Hash(String, String?)
  {
    "EDITOR"                 => editor,
    "ANSIBLE_EDITOR"         => nil,
    "ANSIBLE_CONFIG"         => nil,
    "ANSIBLE_LOCAL_TEMP"     => File.join(dir, "tmp"),
    "ANSIBLE_VAULT_IDENTITY" => nil,
  } of String => String?
end

private def ved_run(dir : String, args : Array(String), editor : String? = "./append") : {Int32, String, String}
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(VED_VAULT, args, input: Process::Redirect::Close, output: stdout, error: stderr,
    chdir: dir, env: ved_env(dir, editor))
  {status.exit_code? || -status.exit_signal?.not_nil!.value, stdout.to_s, stderr.to_s}
end

private def ved_create(dir : String, file : String, editor : String = "./append") : {Int32, String, String}
  ved_run(dir, ["create", "--vault-password-file", "pass.txt", "--skip-tty-check", file], editor)
end

private def ved_edit(dir : String, file : String, editor : String = "./append", pass : String = "pass.txt") : {Int32, String, String}
  ved_run(dir, ["edit", "--vault-password-file", pass, file], editor)
end

private def ved_view(dir : String, file : String) : String
  code, out, err = ved_run(dir, ["view", "--vault-password-file", "pass.txt", file])
  err.must_equal("")
  code.must_equal(0)
  out
end

private def ved_no_leftovers(dir : String) : Nil
  Dir.children(File.join(dir, "tmp")).must_equal([] of String)
end

describe "krikri-vault create and edit" do
  it "creates an encrypted 0600 file from what the editor wrote, in a private temp file" do
    dir = ved_dir
    ved_editor(dir, "look", %{stat -c '%a' "$1" "$(dirname "$1")"; case "$1" in *.yml) echo ext-ok;; esac; echo 'a: 1' >> "$1"})
    code, out, err = ved_create(dir, "new.yml", "./look")
    {code, out, err}.must_equal({0, "600\n700\next-ok\n", ""})
    File.read(File.join(dir, "new.yml")).lines.first.must_equal("$ANSIBLE_VAULT;1.1;AES256")
    File.info(File.join(dir, "new.yml")).permissions.value.must_equal(0o600)
    ved_view(dir, "new.yml").must_equal("a: 1\n")
    ved_no_leftovers(dir)
  end

  it "refuses create without a terminal, over an existing file, or with two names" do
    dir = ved_dir
    code, _, err = ved_run(dir, ["create", "--vault-password-file", "pass.txt", "new.yml"])
    {code, err}.must_equal({5, "[ERROR]: not a tty, editor cannot be opened\n"})

    File.write(File.join(dir, "have.yml"), "keep\n")
    code, _, err = ved_create(dir, "have.yml")
    {code, err}.must_equal({1, "[ERROR]: have.yml exists, please use 'edit' instead\n"})
    File.read(File.join(dir, "have.yml")).must_equal("keep\n")

    code, _, err = ved_run(dir, ["create", "--vault-password-file", "pass.txt", "--skip-tty-check", "a", "b"])
    {code, err}.must_equal({5, "[ERROR]: krikri-vault create can take only one filename argument\n"})
    ved_no_leftovers(dir)
  end

  it "creates missing directories and reports one it cannot write" do
    dir = ved_dir
    code, _, err = ved_create(dir, "a/b/new.yml")
    {code, err}.must_equal({0, "[WARNING]: a/b does not exist, creating...\n"})
    File.info(File.join(dir, "a/b")).permissions.value.must_equal(0o700)

    FileUtils.mkdir_p(File.join(dir, "ro"))
    File.chmod(File.join(dir, "ro"), 0o500)
    begin
      code, _, err = ved_create(dir, "ro/new.yml")
      {code, err}.must_equal({250, "[ERROR]: Unexpected Exception, this is probably a bug: [Errno 13] Permission denied: 'ro/new.yml'\n"})
    ensure
      File.chmod(File.join(dir, "ro"), 0o700)
    end
    ved_no_leftovers(dir)
  end

  it "removes the plaintext and leaves the target alone when the editor fails" do
    dir = ved_dir
    ved_create(dir, "f.yml")[0].must_equal(0)
    before = File.read(File.join(dir, "f.yml"))
    ved_editor(dir, "die", "kill -TERM $$")
    ved_editor(dir, "gone", %(rm -f -- "$1"))

    {
      "./fail"        => "returned non-zero exit status 3.\n",
      "./die"         => "died with <Signals.SIGTERM: 15>.\n",
      "./nonexistent" => "[Errno 2] No such file or directory: './nonexistent'\n",
      "./pass.txt"    => "[Errno 13] Permission denied: './pass.txt'\n",
    }.each do |editor, ending|
      code, _, err = ved_edit(dir, "f.yml", editor)
      code.must_equal(1)
      assert err.starts_with?("[ERROR]: Unable to execute the command \"#{editor} "), err
      assert err.ends_with?(ending), err
      ved_no_leftovers(dir)
    end

    code, _, err = ved_edit(dir, "f.yml", "./gone")
    code.must_equal(1)
    assert err.starts_with?("[ERROR]: Unable to read source file ("), err

    code, _, err = ved_edit(dir, "f.yml", "'unclosed")
    {code, err}.must_equal({250, "[ERROR]: Unexpected Exception, this is probably a bug: No closing quotation\n"})

    File.read(File.join(dir, "f.yml")).must_equal(before)
    ved_no_leftovers(dir)
  end

  it "does not rewrite a file the editor left unchanged" do
    dir = ved_dir
    ved_create(dir, "f.yml")[0].must_equal(0)
    before = File.read(File.join(dir, "f.yml"))
    ved_edit(dir, "f.yml", "./noop").must_equal({0, "", ""})
    File.read(File.join(dir, "f.yml")).must_equal(before)
    ved_no_leftovers(dir)
  end

  it "reads a file the editor replaced by rename, follows a symlink, keeps the mode and clears swap files" do
    dir = ved_dir
    ved_create(dir, "f.yml")[0].must_equal(0)
    File.chmod(File.join(dir, "f.yml"), 0o640)
    File.symlink("f.yml", File.join(dir, "link.yml"))
    ved_editor(dir, "vim", %(cp "$1" "$1~"; echo swap > "$(dirname "$1")/.swp"; echo renamed > "$1.new"; mv "$1.new" "$1"))

    ved_edit(dir, "link.yml", "./vim").must_equal({0, "", ""})
    File.symlink?(File.join(dir, "link.yml")).must_equal(true)
    File.info(File.join(dir, "f.yml")).permissions.value.must_equal(0o640)
    ved_view(dir, "f.yml").must_equal("renamed\n")
    ved_no_leftovers(dir)
  end

  it "keeps the file's vault id whatever --encrypt-vault-id says" do
    dir = ved_dir
    File.write(File.join(dir, "f.yml"), "a: 1\n")
    ved_run(dir, ["encrypt", "--vault-id", "dev@pass.txt", "f.yml"])[0].must_equal(0)
    code, _, _ = ved_run(dir, ["edit", "--vault-id", "x@wrong.txt", "--vault-id", "other@pass.txt",
                               "--encrypt-vault-id", "x", "f.yml"])
    code.must_equal(0)
    File.read(File.join(dir, "f.yml")).lines.first.must_equal("$ANSIBLE_VAULT;1.2;AES256;dev")
    ved_view(dir, "f.yml").must_equal("a: 1\nadded\n")
  end

  it "fails to edit a plain file or with a wrong password without opening the editor" do
    dir = ved_dir
    File.write(File.join(dir, "plain.yml"), "hi\n")
    path = File.realpath(File.join(dir, "plain.yml"))
    code, _, err = ved_edit(dir, "plain.yml")
    code.must_equal(1)
    err.must_equal("[ERROR]: Failed to edit '#{path}': Input is not vault encrypted data.\n\n" \
                   "Failed to edit '#{path}'.\n\n<<< caused by >>>\n\nInput is not vault encrypted data.\nOrigin: #{path}\n\n")

    ved_create(dir, "f.yml")[0].must_equal(0)
    code, _, err = ved_edit(dir, "f.yml", pass: "wrong.txt")
    code.must_equal(1)
    assert err.includes?("Decryption failed (no vault secrets were found that could decrypt)."), err
    ved_no_leftovers(dir)
  end

  it "takes the editor from ansible.cfg when the environment names none" do
    dir = ved_dir
    File.write(File.join(dir, "ansible.cfg"), "[defaults]\neditor = ./fail\n")
    code, _, err = ved_run(dir, ["create", "--vault-password-file", "pass.txt", "--skip-tty-check", "f.yml"], nil)
    code.must_equal(1)
    assert err.starts_with?("[ERROR]: Unable to execute the command \"./fail "), err
    ved_no_leftovers(dir)
  end

  it "removes the plaintext when signalled while the editor is open" do
    dir = ved_dir
    ved_create(dir, "f.yml")[0].must_equal(0)
    before = File.read(File.join(dir, "f.yml"))
    {"INT" => 99, "TERM" => -15, "HUP" => -1, "QUIT" => -3}.each do |name, expected|
      # an editor that ignores the signal itself and would go on to write
      ved_editor(dir, "sig", %(trap '' INT TERM HUP QUIT; kill -#{name} $PPID; sleep 1; echo late >> "$1"))
      code, _, err = ved_edit(dir, "f.yml", "./sig")
      code.must_equal(expected)
      err.must_equal(name == "INT" ? "[ERROR]: User interrupted execution\n" : "")
      File.read(File.join(dir, "f.yml")).must_equal(before)
      ved_no_leftovers(dir)
    end
  end

  it "gives the editor the terminal, and survives a Ctrl-C typed at it" do
    skip "needs script(1)" unless Process.find_executable("script")
    dir = ved_dir
    ved_editor(dir, "tty", %([ -t 0 ] && [ -t 1 ] && echo typed >> "$1"))
    command = "#{VED_VAULT} create --vault-password-file pass.txt f.yml"
    status = Process.run("script", ["-qec", command, "/dev/null"], input: Process::Redirect::Close,
      output: Process::Redirect::Close, chdir: dir, env: ved_env(dir, "./tty"))
    status.exit_code.must_equal(0)
    ved_view(dir, "f.yml").must_equal("typed\n")
    ved_no_leftovers(dir)

    # Ctrl-C at a terminal signals the whole foreground group
    # (exec: script(1) runs this through $SHELL, and a dash left waiting there
    # dies of the signal too and reports 130 instead of our exit code)
    ved_editor(dir, "ctrlc", "kill -INT 0; sleep 1")
    output = IO::Memory.new
    status = Process.run("script", ["-qec", "exec #{VED_VAULT} edit --vault-password-file pass.txt f.yml", "/dev/null"],
      input: Process::Redirect::Close, output: output, chdir: dir, env: ved_env(dir, "./ctrlc"))
    status.exit_code.must_equal(99)
    assert output.to_s.includes?("User interrupted execution"), output.to_s
    ved_view(dir, "f.yml").must_equal("typed\n")
    ved_no_leftovers(dir)
  end
end

# Python's shlex.split, as captured from CPython.
describe Krikri::VaultEditor do
  it "splits the editor setting the way shlex does" do
    {
      "vi"                  => ["vi"],
      "code -w"             => ["code", "-w"],
      %(ed -x "a b")        => ["ed", "-x", "a b"],
      "a\\ b c"             => ["a b", "c"],
      "'a \\ b'"            => ["a \\ b"],
      %("a \\$ \\\\ \\" b") => [%(a \\$ \\ " b)],
      "x '' y"              => ["x", "", "y"],
      "a#b # c"             => ["a#b", "#", "c"],
      "  \t\n "             => [] of String,
    }.each do |text, words|
      Krikri::VaultEditor.split_command(text).must_equal(words)
    end
  end

  it "fails on an open quote or a trailing backslash" do
    {"'ab" => "No closing quotation", "a\\" => "No escaped character", %("a\\) => "No escaped character"}.each do |text, cause|
      error = assert_raises(Krikri::VaultEditor::Error) { Krikri::VaultEditor.split_command(text) }
      error.message.must_equal("Unexpected Exception, this is probably a bug: #{cause}")
      error.code.must_equal(250)
    end
  end
end
