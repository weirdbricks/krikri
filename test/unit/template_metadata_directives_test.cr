require "../minitest_helper"
require "file_utils"
require "../../src/krikri/ansible_config"
require "../../src/krikri/plugin_helpers/template_metadata"
require "../../src/krikri/plugin_helpers/template_directives"

private def with_managed_str_cfg(content : String, & : ->)
  dir = PluginSpecHelper.tmp_path("template-metadata-cfg-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  File.write(File.join(dir, "ansible.cfg"), content)

  saved = ENV["ANSIBLE_CONFIG"]?
  ENV["ANSIBLE_CONFIG"] = File.join(dir, "ansible.cfg")
  begin
    Krikri::AnsibleConfig.base_dir = dir
    yield
  ensure
    Krikri::AnsibleConfig.base_dir = Dir.current
    if saved
      ENV["ANSIBLE_CONFIG"] = saved
    else
      ENV.delete("ANSIBLE_CONFIG")
    end
  end
end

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

describe "template metadata ansible_managed config" do
  exclusive!

  it "formats [defaults] ansible_managed with named fields and strftime at the template mtime" do
    path = PluginSpecHelper.tmp_path("template_metadata_configured_test.j2")
    File.write(path, "hello\n")
    mtime = Time.local(2020, 5, 6, 7, 8, 9)
    File.utime(mtime, mtime, path)

    with_managed_str_cfg("[defaults]\nansible_managed = Built %Y from {file} by {uid} on {host}\ndeprecation_warnings = False\n") do
      meta = Krikri::PluginHelpers::TemplateMetadata.generate(
        "templates/meta.j2", path, include_ansible_managed: true)
      meta.ansible_managed.must_equal(
        "Built 2020 from templates/meta.j2 by #{meta.uid.raw} on #{System.hostname}")
    end
  end

  it "escapes doubled braces the way Python str.format does" do
    path = PluginSpecHelper.tmp_path("template_metadata_escaped_braces_test.j2")
    File.write(path, "hello\n")
    mtime = Time.local(2020, 5, 6, 7, 8, 9)
    File.utime(mtime, mtime, path)

    with_managed_str_cfg("[defaults]\nansible_managed = {{literal}} %Y {file}\ndeprecation_warnings = False\n") do
      meta = Krikri::PluginHelpers::TemplateMetadata.generate(
        "managed.j2", path, include_ansible_managed: true)
      meta.ansible_managed.must_equal("{literal} 2020 managed.j2")
    end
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

  it "decodes Python string escapes in quoted header values" do
    directive, _ = Krikri::PluginHelpers::TemplateDirectives.parse(
      "#jinja2: block_start_string: \"\\x41\\102\\u0043\\U00000044\\N{LATIN SMALL LETTER E}\\q\\n\", " \
      "variable_start_string: '\\x7b\\x7b'\nbody\n")
    directive.block_start_string.must_equal("ABCDe\\q\n")
    directive.variable_start_string.must_equal("{{")
  end

  it "reports CPython's unicodeescape error for a malformed quoted escape" do
    error = assert_raises(Krikri::PluginHelpers::TemplateDirectives::Error) do
      Krikri::PluginHelpers::TemplateDirectives.parse("#jinja2: block_start_string: \"\\x4\"\nbody\n")
    end
    error.message.must_equal(
      "(unicode error) 'unicodeescape' codec can't decode bytes in position 0-2: truncated \\xXX escape (<unknown>, line 1)")
  end

  it "raises TemplateOverrides' validation error for a quoted bool" do
    error = assert_raises(Krikri::PluginHelpers::TemplateDirectives::Error) do
      Krikri::PluginHelpers::TemplateDirectives.parse("#jinja2: trim_blocks: \"true\"\nbody\n")
    end
    error.message.must_equal("TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'str'>")
  end

  it "reports invalid Python syntax before literal_eval's malformed-node ValueError" do
    syntax_error = assert_raises(Krikri::PluginHelpers::TemplateDirectives::Error) do
      Krikri::PluginHelpers::TemplateDirectives.parse("#jinja2: trim_blocks: True+\nbody\n")
    end
    syntax_error.message.must_equal("invalid syntax (<unknown>, line 1)")

    value_error = assert_raises(Krikri::PluginHelpers::TemplateDirectives::Error) do
      Krikri::PluginHelpers::TemplateDirectives.parse("#jinja2: trim_blocks: true\nbody\n")
    end
    value_error.message.must_equal(
      "malformed node or string on line 1: <ast.Name object at 0x000000000000>")
  end

  it "reports a Python bytes literal by its bytes type name" do
    [%q(b"A"), %q(b'A')].each do |literal|
      error = assert_raises(Krikri::PluginHelpers::TemplateDirectives::Error) do
        Krikri::PluginHelpers::TemplateDirectives.parse("#jinja2: variable_start_string: #{literal}\nbody\n")
      end
      error.message.must_equal("TemplateOverrides.variable_start_string must be <class 'str'> instead of <class 'bytes'>")
    end
  end

  it "rewrites line_statement_prefix lines into block tags, consuming trailing whitespace" do
    directive, content = Krikri::PluginHelpers::TemplateDirectives.parse(
      "#jinja2: line_statement_prefix: '#'\n# for i in [1, 2]\n\nitem {{ i }}\n# endfor\ntail\n")
    options = Krikri::PluginHelpers::TemplateDirectives.lexer_options({} of String => String, directive)
    rewritten = Krikri::PluginHelpers::TemplateDirectives.apply_line_prefixes(content, directive, options)
    rewritten.must_equal("{% for i in [1, 2] +%}item {{ i }}\n{% endfor +%}tail\n")
  end

  it "keeps the next line's indentation after a line statement" do
    directive, content = Krikri::PluginHelpers::TemplateDirectives.parse(
      "#jinja2: line_statement_prefix: '#'\n# for i in [1, 2]\n   item {{ i }}\n# endfor\n")
    options = Krikri::PluginHelpers::TemplateDirectives.lexer_options({} of String => String, directive)
    rewritten = Krikri::PluginHelpers::TemplateDirectives.apply_line_prefixes(content, directive, options)
    rewritten.must_equal("{% for i in [1, 2] +%}   item {{ i }}\n{% endfor +%}")
  end

  it "keeps a line statement's multi-line string literal intact" do
    directive, content = Krikri::PluginHelpers::TemplateDirectives.parse(
      "#jinja2: line_statement_prefix: '#'\n# set x = \"a\nb\"\n{{ x }}\n")
    options = Krikri::PluginHelpers::TemplateDirectives.lexer_options({} of String => String, directive)
    rewritten = Krikri::PluginHelpers::TemplateDirectives.apply_line_prefixes(content, directive, options)
    rewritten.must_equal("{% set x = \"a\nb\" +%}{{ x }}\n")
  end

  it "removes line_comment_prefix text while keeping the line ending" do
    directive, content = Krikri::PluginHelpers::TemplateDirectives.parse(
      "#jinja2: line_comment_prefix: '##'\nkeep ## drop this\n  ## whole line\ntail ## inline\n")
    options = Krikri::PluginHelpers::TemplateDirectives.lexer_options({} of String => String, directive)
    rewritten = Krikri::PluginHelpers::TemplateDirectives.apply_line_prefixes(content, directive, options)
    rewritten.must_equal("keep\n\ntail\n")
  end

  it "leaves line-prefix-looking text inside raw blocks and tags untouched" do
    directive, content = Krikri::PluginHelpers::TemplateDirectives.parse(
      "#jinja2: line_statement_prefix: '#', line_comment_prefix: '##'\n" \
      "{% raw %}\n# not a statement\n## not a comment\n{% endraw %}\n" \
      "{{ '## not a comment' }}\n")
    options = Krikri::PluginHelpers::TemplateDirectives.lexer_options({} of String => String, directive)
    rewritten = Krikri::PluginHelpers::TemplateDirectives.apply_line_prefixes(content, directive, options)
    rewritten.must_equal(content)
  end

  it "reports equal start delimiter strings before any render" do
    error = Krikri::PluginHelpers::TemplateDirectives.distinct_start_strings_error("<%", "<%", "{#")
    error.must_equal("Block, variable and comment start strings must be different.")
    Krikri::PluginHelpers::TemplateDirectives.distinct_start_strings_error("{%", "{{", "{#").must_be_nil
  end
end
