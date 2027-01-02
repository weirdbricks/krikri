require "../minitest_helper"
require "file_utils"
require "../../src/krikri/host"
require "../../src/krikri/template_action_plugin"
require "../../src/krikri/task_executor/error_block"

# Regression: gzevd.docuum's docuum.service.j2 uses `{%+ if ... +%}`
# around its optional service directives. A previous renderer workaround
# pre-stripped the `+` markers (`{%+`/`+%}` -> `{%`/`%}`) because the Jinja engine
# 0.9.0 couldn't parse them at all; with trim_blocks on (the default
# here) that ate the newline the `+%}` was there to preserve, rendering
# `ExecStart=... StandardOutput=syslog` on ONE line - systemd then fed
# "StandardOutput=syslog" to docuum as a CLI argument, the service
# exited instantly and crash-looped into the start-limit `failed` state,
# and the WARM rerun's `systemd: state=started` failed outright while
# Ansible reported ok. The vendored the Jinja engine fork now parses `+`
# natively, so the workaround is strictly a regression - this spec pins
# the full plugin path (template: action, real file, trim_blocks on) to
# the correct newline-preserving behavior.
describe Krikri::TemplateActionPlugin do
  it "renders a `{%+ if ... +%}` template keeping the newlines" do
    tmp = File.tempname("plus-modifier", ".j2")
    File.write(tmp, "ExecStart=/usr/bin/docuum {%+ if true +%}\n" \
                    "StandardOutput=syslog\n" \
                    "{%+ endif +%}\n" \
                    "Restart=on-failure")

    plugin = Krikri::TemplateActionPlugin.new(
      {"src" => tmp, "dest" => "/tmp/plus-modifier-test"} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    )
    result = plugin.execute

    result.success?.must_equal(true)
    # Ansible appends only the difference between the source's and the render's trailing newlines, and this source has none.
    result.modified_params.not_nil!["content"].must_equal(
      "ExecStart=/usr/bin/docuum \nStandardOutput=syslog\n\nRestart=on-failure"
    )
  ensure
    File.delete(tmp) if tmp && File.exists?(tmp)
  end

  it "rejects a list-valued string option through ensure_type's native error" do
    list = Krikri::LIST_PARAM_PREFIX + Krikri.encode_native_wire_json(JSON.parse("[1]"))
    plugin = Krikri::TemplateActionPlugin.new(
      {"src" => list, "dest" => "/tmp/ensure-type-list-test"} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    )
    result = plugin.execute

    result.success?.must_equal(false)
    result.error_message.must_equal("Task failed: Invalid value provided for 'string': [1]")
    result.error_detail?.must_equal("Invalid value provided for 'string': [1]")
  end

  # Issue #1988: a filter name the engine does not know fails the whole
  # template at COMPILE time, and real tags that crash with the template
  # file at the failing tag's line and no column - so its Origin block is
  # `file:line` plus the excerpt and a full-line caret run, not the
  # bodyless `Origin: file` the runtime crash paths carry.
  it "reports an unknown filter's Origin at the tag's line, with the excerpt" do
    dir = PluginSpecHelper.tmp_path("unknown-filter-origin")
    Dir.mkdir_p(dir)
    path = File.join(dir, "rpmmacros.j2")
    File.write(path, "{{ ansible_managed | comment }}\n\n{{ rpmbuild_macros | encode_ini(delimiter=\" \") }}\n")

    plugin = Krikri::TemplateActionPlugin.new(
      {"src" => path, "dest" => File.join(dir, ".rpmmacros")} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    )
    result = plugin.execute

    result.success?.must_equal(false)
    result.error_detail?.must_equal("Syntax error in template: No filter named 'encode_ini'.")
    result.error_origin?.must_equal(path)
    result.error_origin_line?.must_equal(3)
    Krikri::ErrorBlock.line_origin_context(path, 3).must_equal(
      "Origin: #{path}:3\n\n" \
      "1 {{ ansible_managed | comment }}\n" \
      "2\n" \
      "3 {{ rpmbuild_macros | encode_ini(delimiter=\" \") }}\n" \
      "  #{"^" * 49}"
    )
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # Issue #2235: ansible keeps the trailing newline a template SOURCE ends
  # with even when the render's whole output is "", because the top-up runs
  # before the empty result reaches the file. The 0-byte file krikri wrote
  # instead is what made lifeofguenter.nullmailer's warm rerun disagree: its
  # adminaddr.j2 (`{{ nullmailer_adminaddr }}`, default '') renders empty,
  # and anything that rewrites that file between runs (there, the nullmailer
  # package install) reads as a change on real and as a no-op here.
  it "keeps the source's trailing newline when an emitted node renders empty" do
    dir = PluginSpecHelper.tmp_path("empty-render-newline")
    Dir.mkdir_p(dir)

    written = {} of String => String
    {"empty_node" => "{{ empty }}\n", "silent_block" => "{% if flag %}{{ empty }}{% endif %}\n"}.each do |name, body|
      path = File.join(dir, "#{name}.j2")
      File.write(path, body)
      plugin = Krikri::TemplateActionPlugin.new(
        {"src" => path, "dest" => File.join(dir, name)} of String => String,
        {"empty" => JSON::Any.new(""), "flag" => JSON::Any.new(false)} of String => JSON::Any,
        Krikri::Host.new("testhost")
      )
      result = plugin.execute
      result.success?.must_equal(true)
      written[name] = result.modified_params.not_nil!["content"]
    end

    # One `{{ }}` node printed "" -> a str result -> ansible tops it up.
    written["empty_node"].must_equal("\n")
    # No node emitted at all -> None -> no top-up: a genuine 0-byte file.
    written["silent_block"].must_equal("")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # round 2 gap BW-001/WS-025/WS-026: new krikri-jinja stores a set
  # block's single output chunk natively; the template module writes the
  # value's Python str() text (list repr "[1, 2]") and the type probe
  # inside the template sees the native list, not a string.
  it "writes a native set-tag container as its Python str() text" do
    dir = PluginSpecHelper.tmp_path("native-set-container")
    Dir.mkdir_p(dir)
    {"container.j2" => "{% set x = [1, 2] %}{{ x }}",
     "blockset.j2"  => "{% set x %}{{ [1, 2] }}{% endset %}{{ x is string }}:{{ x | length }}"}.each do |name, body|
      path = File.join(dir, name)
      File.write(path, body)
      plugin = Krikri::TemplateActionPlugin.new(
        {"src" => path, "dest" => File.join(dir, "#{name}.out")} of String => String,
        {} of String => JSON::Any,
        Krikri::Host.new("testhost")
      )
      result = plugin.execute
      result.success?.must_equal(true)
      expected = name == "container.j2" ? "[1, 2]" : "False:2"
      result.modified_params.not_nil!["content"].must_equal(expected)
    end
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # round 2 gap WS-021: the text-level Jinja compat rewrites (TAG_IF_ELIF
  # wrapping conditions with `| pytruthy`) must not touch a `{% raw %}`
  # body - ansible emits raw bodies byte-for-byte verbatim.
  it "keeps {% if %} tags inside a {% raw %} block verbatim" do
    dir = PluginSpecHelper.tmp_path("raw-block-verbatim")
    Dir.mkdir_p(dir)
    path = File.join(dir, "raw.j2")
    File.write(path, "pre\n{% raw %}\n{{ x }}\n{% if y %}z{% endif %}\n{% endraw %}\npost")
    plugin = Krikri::TemplateActionPlugin.new(
      {"src" => path, "dest" => File.join(dir, "raw.out")} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    )
    result = plugin.execute
    result.success?.must_equal(true)
    result.modified_params.not_nil!["content"].must_equal(
      "pre\n\n{{ x }}\n{% if y %}z{% endif %}\npost"
    )
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # Issue #3038: a template's `.split(sep)[N]` must index the split result,
  # not pass N as maxsplit to the split filter, and a no-arg `.split()[N]`
  # must keep the whitespace-splitting form instead of an empty separator.
  it "indexes a template's Python-style split result instead of capping maxsplit" do
    dir = PluginSpecHelper.tmp_path("split-method-index")
    Dir.mkdir_p(dir)
    path = File.join(dir, "zone.j2")
    File.write(path, "{{ ip.split('.')[2] }} {{ words.split()[1] }}")
    plugin = Krikri::TemplateActionPlugin.new(
      {"src" => path, "dest" => File.join(dir, "zone.out")} of String => String,
      {"ip" => JSON::Any.new("10.20.30.40"), "words" => JSON::Any.new("one  two three")} of String => JSON::Any,
      Krikri::Host.new("testhost")
    )
    result = plugin.execute

    result.success?.must_equal(true)
    result.modified_params.not_nil!["content"].must_equal("30 two")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # Issue #3742: the rendered content stays escaped until BasePlugin's one
  # wire-boundary unescape; unescaping here corrupted sentinel-shaped values.
  it "leaves sentinel-shaped variable and verbatim template text for the single wire unescape" do
    dir = PluginSpecHelper.tmp_path("template-marker-unescape")
    Dir.mkdir_p(dir)
    raw = "\u{E000}\u{E000}N"
    {"var.j2" => "{{ x }}\n", "verbatim.txt" => "#{raw}\n"}.each do |name, body|
      path = File.join(dir, name)
      File.write(path, body)
      plugin = Krikri::TemplateActionPlugin.new(
        {"src" => path, "dest" => File.join(dir, "#{name}.out")} of String => String,
        {"x" => JSON::Any.new(Krikri.escape_user_markers(raw))} of String => JSON::Any,
        Krikri::Host.new("testhost")
      )
      result = plugin.execute
      result.success?.must_equal(true)
      content = result.modified_params.not_nil!["content"]
      Krikri.unescape_user_markers(content).must_equal("#{raw}\n")
    end
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # Real ansible words an out-of-range subscript on a plain list/tuple as
  # "object of type '<type>' has no attribute <index>" (live-verified vs
  # 2.21.6, including the filter-produced list `.split()[2]` used by
  # luisarizmendi.ocp_prereq_role's named.conf.j2).
  it "words an out-of-range split index like ansible-core" do
    dir = PluginSpecHelper.tmp_path("split-method-index-miss")
    Dir.mkdir_p(dir)
    path = File.join(dir, "zone.j2")
    File.write(path, "{{ ip.split('.')[2] }}")
    plugin = Krikri::TemplateActionPlugin.new(
      {"src" => path, "dest" => File.join(dir, "zone.out")} of String => String,
      {"ip" => JSON::Any.new("")} of String => JSON::Any,
      Krikri::Host.new("testhost")
    )
    result = plugin.execute

    result.success?.must_equal(false)
    result.error_message.must_equal("Task failed: object of type 'list' has no attribute 2")
    result.error_detail?.must_equal("object of type 'list' has no attribute 2")
    result.error_origin?.must_equal(path)
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # Issue #3741: template's trim_blocks/lstrip_blocks use Ansible's
  # boolean(value, strict=False) - whitespace-stripped, case-insensitive
  # y/yes/on/1/true/t spellings and native true/1/1.0 - not an exact-match
  # four-spelling check.
  it "accepts Ansible boolean spellings for trim_blocks" do
    dir = PluginSpecHelper.tmp_path("trim-blocks-bool-spellings")
    Dir.mkdir_p(dir)
    body = "{% if true %}\nline\n{% endif %}\n"
    [
      {"y-spaces", " y ", "line\n"},
      {"native-float", Krikri::NON_STRING_PARAM_PREFIX + "1.0", "line\n"},
      {"quoted-float-text", "1.0", "\nline\n"},
      {"off", "off", "\nline\n"},
    ].each do |name, trim, expected|
      path = File.join(dir, "#{name}.j2")
      File.write(path, body)
      plugin = Krikri::TemplateActionPlugin.new(
        {"src" => path, "dest" => File.join(dir, name), "trim_blocks" => trim} of String => String,
        {} of String => JSON::Any,
        Krikri::Host.new("testhost")
      )
      result = plugin.execute
      result.success?.must_equal(true)
      result.modified_params.not_nil!["content"].must_equal(expected)
    end
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "accepts Ansible boolean spellings for lstrip_blocks" do
    dir = PluginSpecHelper.tmp_path("lstrip-blocks-bool-spellings")
    Dir.mkdir_p(dir)
    body = "x\n  {% if true %}\nline\n{% endif %}\n"
    [
      {"t-space", " t ", "x\nline\n"},
      {"native-true", Krikri::NON_STRING_PARAM_PREFIX + "true", "x\nline\n"},
      {"false", "false", "x\n  line\n"},
    ].each do |name, lstrip, expected|
      path = File.join(dir, "#{name}.j2")
      File.write(path, body)
      plugin = Krikri::TemplateActionPlugin.new(
        {"src" => path, "dest" => File.join(dir, name), "lstrip_blocks" => lstrip} of String => String,
        {} of String => JSON::Any,
        Krikri::Host.new("testhost")
      )
      result = plugin.execute
      result.success?.must_equal(true)
      result.modified_params.not_nil!["content"].must_equal(expected)
    end
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # Issue #3730: real template's action keeps the task's original args and
  # delegates to copy with src rewired to the rendered temp file, so a task
  # carrying both src and a non-None content: fails copy's mutex check.
  it "fails src plus content as mutually exclusive" do
    dir = PluginSpecHelper.tmp_path("template-src-content")
    Dir.mkdir_p(dir)
    path = File.join(dir, "t.j2")
    File.write(path, "FROM_SRC")
    plugin = Krikri::TemplateActionPlugin.new(
      {"src" => path, "dest" => File.join(dir, "out.txt"), "content" => "ignored"} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    )
    result = plugin.execute

    final = result.final_result.not_nil!
    final["failed"].as_bool.must_equal(true)
    final["changed"].as_bool.must_equal(false)
    final["msg"].as_s.must_equal("src and content are mutually exclusive")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # Issue #3910: an empty dest passes template.py's None check and is only
  # rejected by the copy action it delegates to AFTER the source is found
  # and rendered, so a missing or broken template reports its own error
  # first and dest is required wins over the src/content mutex.
  it "rejects an empty dest only after the template search and render" do
    dir = PluginSpecHelper.tmp_path("template-empty-dest-order")
    Dir.mkdir_p(dir)
    found = File.join(dir, "found.j2")
    broken = File.join(dir, "broken.j2")
    File.write(found, "FROM_SRC")
    File.write(broken, "{{ broken ")

    missing = Krikri::TemplateActionPlugin.new(
      {"src" => File.join(dir, "missing.j2"), "dest" => ""} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    ).execute
    missing.success?.must_equal(false)
    missing.error_message.must_include("Could not find or access")

    syntax = Krikri::TemplateActionPlugin.new(
      {"src" => broken, "dest" => ""} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    ).execute
    syntax.success?.must_equal(false)
    syntax.error_message.must_include("Syntax error in template")

    empty_dest = Krikri::TemplateActionPlugin.new(
      {"src" => found, "dest" => ""} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    ).execute
    final = empty_dest.final_result.not_nil!
    final["failed"].as_bool.must_equal(true)
    final["changed"].as_bool.must_equal(false)
    final["msg"].as_s.must_equal("dest is required")

    with_content = Krikri::TemplateActionPlugin.new(
      {"src" => found, "dest" => "", "content" => "ignored"} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    ).execute
    with_content.final_result.not_nil!["msg"].as_s.must_equal("dest is required")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "treats a null content beside src as absent" do
    dir = PluginSpecHelper.tmp_path("template-null-content")
    Dir.mkdir_p(dir)
    path = File.join(dir, "t.j2")
    File.write(path, "FROM_SRC")
    plugin = Krikri::TemplateActionPlugin.new(
      {"src" => path, "dest" => File.join(dir, "out.txt"), "content" => Krikri::NONE_SENTINEL} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    )
    result = plugin.execute

    result.success?.must_equal(true)
    result.final_result.must_be_nil
    result.modified_params.not_nil!["content"].must_equal("FROM_SRC")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # Issue #3911: the copy action real delegates to rejects its internal
  # parameters before the required/mutex chain.
  it "rejects copy internal params before the delegated mutex check" do
    dir = PluginSpecHelper.tmp_path("template-internal-param")
    Dir.mkdir_p(dir)
    path = File.join(dir, "t.j2")
    File.write(path, "FROM_SRC")
    {"_original_basename", "_diff_peek"}.each do |key|
      params = {"src" => path, "dest" => File.join(dir, "out.txt"), "content" => "ignored"} of String => String
      params[key] = "z"
      plugin = Krikri::TemplateActionPlugin.new(params, {} of String => JSON::Any, Krikri::Host.new("testhost"))
      result = plugin.execute

      result.success?.must_equal(false)
      result.action_level?.must_equal(true)
      result.error_message.must_equal(%(Invalid parameter specified: "#{key}"))
    end
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "treats an explicit null internal param as absent" do
    dir = PluginSpecHelper.tmp_path("template-null-internal")
    Dir.mkdir_p(dir)
    path = File.join(dir, "t.j2")
    File.write(path, "FROM_SRC")
    plugin = Krikri::TemplateActionPlugin.new(
      {"src" => path, "dest" => File.join(dir, "out.txt"), "_original_basename" => Krikri::NONE_SENTINEL} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    )
    result = plugin.execute

    result.success?.must_equal(true)
    result.modified_params.not_nil!["content"].must_equal("FROM_SRC")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # Issue #3734: DataLoader.get_text_file_contents decrypts a vault-armored
  # template source before the UTF-8 decode, so a vaulted t.j2 renders its
  # plaintext instead of copying the $ANSIBLE_VAULT armor to dest.
  it "decrypts a vault-armored template source before rendering" do
    with_vault do
      dir = PluginSpecHelper.tmp_path("vaulted-template")
      Dir.mkdir_p(dir)
      path = File.join(dir, "t.j2")
      File.write(path, Krikri::Vault.encrypt("secret={{ x }}\n", "spec-vault-pass"))
      Krikri::Vault.password = "spec-vault-pass"

      plugin = Krikri::TemplateActionPlugin.new(
        {"src" => path, "dest" => File.join(dir, "out.txt")} of String => String,
        {"x" => JSON::Any.new("DECRYPTED")} of String => JSON::Any,
        Krikri::Host.new("testhost")
      )
      result = plugin.execute

      result.success?.must_equal(true)
      result.modified_params.not_nil!["content"].must_equal("secret=DECRYPTED\n")
    ensure
      FileUtils.rm_rf(dir) if dir
    end
  end

  # Real's vault decrypt failure inside the template action unwinds as a task
  # crash naming the template file as its cause Origin (live-verified 2.21.6).
  it "reports a vault decrypt failure with the template file as Origin" do
    with_vault do
      dir = PluginSpecHelper.tmp_path("vaulted-template-no-secret")
      Dir.mkdir_p(dir)
      path = File.join(dir, "t.j2")
      File.write(path, Krikri::Vault.encrypt("secret={{ x }}\n", "spec-vault-pass"))

      plugin = Krikri::TemplateActionPlugin.new(
        {"src" => path, "dest" => File.join(dir, "out.txt")} of String => String,
        {} of String => JSON::Any,
        Krikri::Host.new("testhost")
      )
      result = plugin.execute

      result.success?.must_equal(false)
      result.error_detail?.must_equal("Attempting to decrypt but no vault secrets found.")
      result.error_origin?.must_equal(path)
    ensure
      FileUtils.rm_rf(dir) if dir
    end
  end

  # An explicit empty delimiter string is kept by Ansible's args.get, so
  # Jinja lexes with an empty opener (issue #3918). The engine's lexer
  # assumes a two-character opener, so the action plugin remaps empty
  # openers to an equivalent sentinel to reproduce the same expressions.
  it "fails an empty variable_start_string with Jinja's syntax error" do
    dir = PluginSpecHelper.tmp_path("empty-variable-start")
    Dir.mkdir_p(dir)
    path = File.join(dir, "t.j2")
    File.write(path, "{{ 'x' }}\n")
    plugin = Krikri::TemplateActionPlugin.new(
      {"src" => path, "dest" => File.join(dir, "out.txt"), "variable_start_string" => ""} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    )
    result = plugin.execute

    result.success?.must_equal(false)
    result.error_detail?.must_equal("Syntax error in template: expected token ':', got '}'")
    result.error_origin_line?.must_equal(1)
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "fails an empty block_start_string with Jinja's tag error" do
    dir = PluginSpecHelper.tmp_path("empty-block-start")
    Dir.mkdir_p(dir)
    path = File.join(dir, "t.j2")
    File.write(path, "{% if true %}A{% endif %}\n")
    plugin = Krikri::TemplateActionPlugin.new(
      {"src" => path, "dest" => File.join(dir, "out.txt"), "block_start_string" => ""} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    )
    result = plugin.execute

    result.success?.must_equal(false)
    result.error_detail?.must_equal("Syntax error in template: tag name expected")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "fails an empty comment_start_string with Jinja's missing-end error" do
    dir = PluginSpecHelper.tmp_path("empty-comment-start")
    Dir.mkdir_p(dir)
    path = File.join(dir, "t.j2")
    File.write(path, "{# hi #}A\n")
    plugin = Krikri::TemplateActionPlugin.new(
      {"src" => path, "dest" => File.join(dir, "out.txt"), "comment_start_string" => ""} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    )
    result = plugin.execute

    result.success?.must_equal(false)
    result.error_detail?.must_equal("Syntax error in template: Missing end of comment tag")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # Jinja's raw state consumes the body literally until `{% endraw %}` without
  # consulting the root alternation, so an empty comment_start_string must not
  # re-lex `#}` inside a raw body (issue #3987, live-verified vs 2.21.6).
  it "leaves a raw body untouched with an empty comment_start_string" do
    dir = PluginSpecHelper.tmp_path("empty-comment-start-raw")
    Dir.mkdir_p(dir)
    path = File.join(dir, "t.j2")
    File.write(path, "#jinja2: comment_start_string: ''\n{% raw %}a#}b{% endraw %}\n")
    plugin = Krikri::TemplateActionPlugin.new(
      {"src" => path, "dest" => File.join(dir, "out.txt")} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    )
    result = plugin.execute

    result.success?.must_equal(true)
    result.modified_params.not_nil!["content"].must_equal("a#}b\n")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # An empty variable_start_string still matches at EOF after the raw block
  # ends, leaving a dangling print-statement opener real Jinja rejects with
  # `unexpected 'end of template'` (issue #3987, live-verified vs 2.21.6).
  it "fails a raw block with an empty variable_start_string at EOF" do
    dir = PluginSpecHelper.tmp_path("empty-variable-start-raw")
    Dir.mkdir_p(dir)
    path = File.join(dir, "t.j2")
    File.write(path, "#jinja2: variable_start_string: ''\n{% raw %}hello{% endraw %}\n")
    plugin = Krikri::TemplateActionPlugin.new(
      {"src" => path, "dest" => File.join(dir, "out.txt")} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    )
    result = plugin.execute

    result.success?.must_equal(false)
    result.error_detail?.must_equal("Syntax error in template: unexpected 'end of template'")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # Real ansible's template action resolves `mode: preserve` from the
  # controller template source's own os.stat mode before handing it to the
  # copy path; the literal word would otherwise reach the module's mode
  # parser and leave the destination at its creation mode.
  it "resolves mode: preserve from the controller template source" do
    dir = PluginSpecHelper.tmp_path("preserve-source-mode")
    Dir.mkdir_p(dir)
    path = File.join(dir, "secret.j2")
    File.write(path, "token\n")
    File.chmod(path, 0o600)
    plugin = Krikri::TemplateActionPlugin.new(
      {"src" => path, "dest" => File.join(dir, "out.txt"), "mode" => "preserve"} of String => String,
      {} of String => JSON::Any,
      Krikri::Host.new("testhost")
    )
    result = plugin.execute

    result.success?.must_equal(true)
    result.modified_params.not_nil!["mode"].must_equal("0600")
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
