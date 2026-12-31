require "../minitest_helper"
require "../../src/krikri/plugin_helpers/template_metadata"
require "../../src/krikri/plugin_helpers/template_directives"

describe "template metadata helper" do
  it "generates ansible-core's template metadata variables" do
    path = PluginSpecHelper.tmp_path("template_metadata_helper_test.j2")
    File.write(path, "hello\n")

    meta = Krikri::PluginHelpers::TemplateMetadata.generate(
      "templates/meta.j2", path, include_ansible_managed: true, dest_path: "/tmp/out.txt")
    meta.path.must_equal("templates/meta.j2")
    meta.fullpath.must_equal(File.expand_path(path))
    meta.host.must_equal(System.hostname)
    (meta.uid.raw.is_a?(String) || meta.uid.raw.is_a?(Int64)).must_equal(true)
    meta.mtime.wont_be_nil
    meta.destpath.as_s?.must_equal("/tmp/out.txt")
    meta.ansible_managed.must_equal("Ansible managed")

    vars = meta.to_json_vars
    vars["template_path"].as_s.must_equal("templates/meta.j2")
    vars["template_fullpath"].as_s.must_equal(File.expand_path(path))
    vars["template_uid"]?.wont_be_nil
    vars["template_mtime"]?.wont_be_nil
    vars["template_run_date"]?.wont_be_nil
    vars["template_destpath"].as_s.must_equal("/tmp/out.txt")
    vars["ansible_managed"].as_s.must_equal("Ansible managed")
  end

  it "leaves the default ansible_managed out when the caller defined it" do
    path = PluginSpecHelper.tmp_path("template_metadata_no_managed_test.j2")
    File.write(path, "hello\n")

    meta = Krikri::PluginHelpers::TemplateMetadata.generate(
      "templates/meta.j2", path, include_ansible_managed: false)
    meta.ansible_managed.must_be_nil
    meta.to_json_vars.has_key?("ansible_managed").must_equal(false)
    meta.to_json_vars["template_destpath"].raw.must_be_nil
  end
end

describe "template directives helper" do
  it "parses every TemplateOverrides field and overlays base options" do
    directive, content = Krikri::PluginHelpers::TemplateDirectives.parse(
      "#jinja2: trim_blocks: False, variable_start_string: \"[%\", newline_sequence: \"\\r\\n\"\nbody\n")

    directive.present?.must_equal(true)
    directive.trim_blocks.must_equal(false)
    directive.variable_start_string.must_equal("[%")
    directive.newline_sequence.must_equal("\r\n")
    content.must_equal("body\n")

    options = Krikri::PluginHelpers::TemplateDirectives.lexer_options(
      {"lstrip_blocks" => "true"}, directive)
    options.trim_blocks.must_equal(false)
    options.lstrip_blocks.must_equal(true)
    options.var_start.must_equal("[%")
    options.block_start.must_equal("{%")
  end

  it "raises TemplateOverrides' validation error for a quoted bool" do
    error = assert_raises(Krikri::PluginHelpers::TemplateDirectives::Error) do
      Krikri::PluginHelpers::TemplateDirectives.parse("#jinja2: trim_blocks: \"true\"\nbody\n")
    end
    error.message.must_equal("TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'str'>")
  end
end
