require "../minitest_helper"
require "file_utils"
require "../../src/krikri/host"
require "../../src/krikri/template_action_plugin"
require "../../src/krikri/task_executor/error_block"

# Regression: gzevd.docuum's docuum.service.j2 uses `{%+ if ... +%}`
# around its optional service directives. A previous renderer workaround
# pre-stripped the `+` markers (`{%+`/`+%}` -> `{%`/`%}`) because Crinja
# 0.9.0 couldn't parse them at all; with trim_blocks on (the default
# here) that ate the newline the `+%}` was there to preserve, rendering
# `ExecStart=... StandardOutput=syslog` on ONE line - systemd then fed
# "StandardOutput=syslog" to docuum as a CLI argument, the service
# exited instantly and crash-looped into the start-limit `failed` state,
# and the WARM rerun's `systemd: state=started` failed outright while
# Ansible reported ok. The vendored Crinja fork now parses `+`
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
end
