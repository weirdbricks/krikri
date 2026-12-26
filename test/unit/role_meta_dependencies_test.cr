require "../minitest_helper"
require "file_utils"
require "../../src/krikri/role_loader"

# Issue #3551: ansible-core's RoleMetadata._load_dependencies guards with
# Python `if ds:`, so every falsy `dependencies:` value is "no dependencies"
# and only a truthy non-list value is refused. The refusal's Origin is the
# meta document's root mapping (obj=self._ds), not the dependencies key.
describe "RoleLoader meta/main.yml dependencies shapes (issue 3551)" do
  serial!

  @roles_root : String = PluginSpecHelper.tmp_path("role_meta_dependencies_spec")

  before_each do
    @roles_root = PluginSpecHelper.tmp_path("role_meta_dependencies_spec")
    FileUtils.rm_rf(@roles_root) if Dir.exists?(@roles_root)
    Dir.mkdir_p(@roles_root)
  end

  def build_role(name : String, meta : String) : Nil
    role_dir = File.join(@roles_root, "roles", name)
    Dir.mkdir_p(File.join(role_dir, "tasks"))
    File.write(File.join(role_dir, "tasks", "main.yml"),
      "- name: hello\n  ansible.builtin.debug:\n    msg: hi\n")
    Dir.mkdir_p(File.join(role_dir, "meta"))
    File.write(File.join(role_dir, "meta", "main.yml"), meta)
  end

  def roles_yaml(source : String) : Array(YAML::Any)
    YAML.parse(source).as_a
  end

  def fresh_play : Krikri::Play
    Krikri::Play.new("test play", "all")
  end

  it "accepts every Python-falsy dependencies value as no dependencies" do
    {
      "empty mapping" => "{}",
      "empty string"  => "\"\"",
      "false"         => "false",
      "zero"          => "0",
      "zero float"    => "0.0",
      "null"          => "null",
      "empty list"    => "[]",
    }.each do |label, value|
      build_role("falsy_role", "galaxy_info:\n  author: a\ndependencies: #{value}\n")
      tasks, _ = Krikri::RoleLoader.load_roles(roles_yaml("- falsy_role"), fresh_play, @roles_root)
      tasks.map(&.name).must_equal(["hello"], "expected #{label} to mean no dependencies")
    end
  end

  it "refuses every truthy non-list dependencies value at the meta root mapping" do
    {
      "non-empty mapping" => "{foo: bar}",
      "non-empty string"  => "m_dep",
      "true"              => "true",
      "nonzero int"       => "1",
      "nonzero float"     => "1.5",
    }.each do |label, value|
      build_role("truthy_role", "galaxy_info:\n  author: a\ndependencies: #{value}\n")
      ex = assert_raises(Krikri::InvalidRoleDefinitionError) do
        Krikri::RoleLoader.load_roles(roles_yaml("- truthy_role"), fresh_play, @roles_root)
      end
      ex.message.to_s.must_equal("Expected role dependencies to be a list.", "for #{label}")
      render = ex.render
      render.wont_be_nil
      render.to_s.lines.first.must_equal("[ERROR]: Expected role dependencies to be a list.")
      render.to_s.must_include("meta/main.yml:1:1")
      render.to_s.must_include("1 galaxy_info:")
      render.to_s.wont_include("meta/main.yml:3:1")
    end
  end
end
