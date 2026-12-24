require "../minitest_helper"
require "digest/sha1"
require "../../src/krikri/variable_substitutor/expression_evaluator"
require "../../src/krikri/lookup_plugins"

# lookup('password', ...) when the password file cannot be stored (issue
# #3517). The expected texts are ansible-core 2.21.6's OSError wording,
# which the task fails with because nothing catches it; the parent-is-a-
# file shape names the lockfile, whose name is the sha1 of the path.
describe "lookup('password', ...) storage failures" do
  def password_storage_dir(name : String) : String
    dir = PluginSpecHelper.tmp_path("password_storage_#{name}")
    FileUtils.rm_rf(dir) if Dir.exists?(dir)
    Dir.mkdir_p(dir)
    dir
  end

  def evaluate_password(term : String) : String
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    evaluator.evaluate(%(lookup('password', '#{term}')))
  end

  it "fails the task when the password's directory is a regular file, naming the lockfile" do
    dir = password_storage_dir("parent_file")
    File.write(File.join(dir, "blocker"), "not a directory\n")
    path = File.join(dir, "blocker", "pw.txt")
    lockfile = File.join(dir, "blocker", "#{Digest::SHA1.hexdigest(path)}.ansible_lockfile")

    ex = assert_raises(Exception) { evaluate_password(path) }
    ex.message.to_s.must_equal(
      "The lookup plugin 'password' failed: [Errno 20] Not a directory: b'#{lockfile}'")
  end

  it "fails the task when a parent of the directory is a regular file, with makedirs' wording" do
    dir = password_storage_dir("grandparent_file")
    blocker = File.join(dir, "blocker")
    File.write(blocker, "not a directory\n")
    sub = File.join(blocker, "sub")

    ex = assert_raises(Exception) { evaluate_password(File.join(sub, "pw.txt")) }
    ex.message.to_s.must_equal(
      "The lookup plugin 'password' failed: Unable to create local directories b'#{sub}': " \
      "[Errno 20] Not a directory: b'#{sub}'")
    File.exists?(File.join(sub, "pw.txt")).must_equal(false)
  end

  it "fails the task when the password file cannot be opened for writing, and keeps the password out of the error" do
    dir = password_storage_dir("dangling_link")
    target = File.join(dir, "missing-dir", "pw.txt")
    link = File.join(dir, "link.txt")
    File.symlink(target, link)

    ex = assert_raises(Exception) { evaluate_password(link) }
    ex.message.to_s.must_equal(
      "The lookup plugin 'password' failed: [Errno 2] No such file or directory: b'#{link}'")
    ex.message.to_s.includes?("salt=").must_equal(false)
    Dir.children(dir).none?(&.ends_with?(".ansible_lockfile")).must_equal(true)
  end

  it "removes its lockfile after a successful store" do
    dir = password_storage_dir("success")
    path = File.join(dir, "pw.txt")

    first = evaluate_password(path)
    first.wont_be_empty
    File.read(path).must_equal("#{first}\n")
    Dir.children(dir).none?(&.ends_with?(".ansible_lockfile")).must_equal(true)
  end

  it "keeps the spacing of a password path that holds a double space" do
    dir = password_storage_dir("double_space")
    path = File.join(dir, "x y  z.txt")

    evaluate_password("#{path} length=8").size.must_equal(8)
    File.exists?(path).must_equal(true)
  end

  it "fails the lookup on an unbalanced quote in its key=value parameters" do
    dir = password_storage_dir("unbalanced")
    # The term is passed to the plugin directly: a quote inside the
    # evaluator's own '...' literal would not parse as a lookup argument.
    ex = assert_raises(Krikri::LookupPlugins::PasswordLookupError) do
      Krikri::LookupPlugins.password_lookup("#{File.join(dir, "pw.txt")} length='8", nil)
    end
    ex.message.to_s.must_equal(
      "failed at splitting arguments, either an unbalanced jinja2 block or quotes: length='8")
  end
end
