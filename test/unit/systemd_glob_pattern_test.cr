require "../minitest_helper"
require "../../src/krikri/plugin_helpers/systemd_glob_pattern"

describe "Krikri::SystemdGlobPattern" do
  it "reports the first metacharacter in ansible's probe order" do
    Krikri::SystemdGlobPattern.rejection_message("a*b?c[").must_equal(
      "This module does not currently support using glob patterns, found '*' in service name: a*b?c[")
    Krikri::SystemdGlobPattern.rejection_message("a?b[").must_equal(
      "This module does not currently support using glob patterns, found '?' in service name: a?b[")
    Krikri::SystemdGlobPattern.rejection_message("[] + [ 'varnish' ]").must_equal(
      "This module does not currently support using glob patterns, found '[' in service name: [] + [ 'varnish' ]")
  end

  it "accepts a plain unit name" do
    Krikri::SystemdGlobPattern.rejection_message("varnish.service").must_equal(nil)
  end
end

describe "service plugin - glob name guard" do
  it "rejects a glob unit name when dispatching to the systemd module" do
    result = PluginSpecHelper.run("service", {
      "name"  => "[] + [ 'varnish' ]",
      "state" => "restarted",
      "use"   => "systemd",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].to_s.must_equal(
      "This module does not currently support using glob patterns, found '[' in service name: [] + [ 'varnish' ]")
  end
end
