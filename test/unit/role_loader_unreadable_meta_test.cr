require "../minitest_helper"
require "../../src/krikri/role_loader"

# ansible-core refuses a role whose meta/main.yml it cannot read with its
# DataLoader block "An error occurred while trying to read the file '<path>':
# [Errno 13] ...", rc=4 and no Origin. role_loader used to let the IO error
# reach the per-play soft-skip ("Warning: Failed to parse play N"), and the
# dependency walk swallowed it entirely. This is a unit test rather than a
# divergence case because root ignores the 000 mode the test relies on.
describe "unreadable role meta file (role_loader_unreadable_meta_test.cr)" do
  it "raises UnreadableFileError for a meta/main.yml that cannot be read" do
    skip "the suite is running as root: a 000 meta file is still readable" if PluginSpecHelper.running_as_root?

    root = PluginSpecHelper.tmp_path("role_loader_unreadable_meta")
    role_dir = File.join(root, "roles", "locked_role")
    Dir.mkdir_p(File.join(role_dir, "tasks"))
    Dir.mkdir_p(File.join(role_dir, "meta"))
    File.write(File.join(role_dir, "tasks", "main.yml"), "- name: noop\n  debug:\n    msg: hi\n")
    meta_path = File.join(role_dir, "meta", "main.yml")
    File.write(meta_path, "dependencies: []\n")
    File.chmod(meta_path, 0o000)
    begin
      play = Krikri::Play.new("test play", "all")
      roles = YAML.parse("- locked_role").as_a
      ex = assert_raises(Krikri::UnreadableFileError) do
        Krikri::RoleLoader.load_roles(roles, play, root)
      end
      ex.message.to_s.must_match(/\AAn error occurred while trying to read the file '#{Regex.escape(meta_path)}': \[Errno 13\] Permission denied: '#{Regex.escape(meta_path)}'\z/)
      ex.render.must_equal("[ERROR]: #{ex.message}\n")
    ensure
      File.chmod(meta_path, 0o644)
    end
  end
end
