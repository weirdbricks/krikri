require "../minitest_helper"
require "file_utils"
require "../../src/krikri/variable_substitutor"
require "../../src/krikri/collection_index"
require "../../src/krikri/python_lookup_runner"

# Role-local custom `lookup_plugins/*.py` support - see
# PythonLookupRunner for the mechanism (delegates to the controller's
# own python3; every failure either degrades to the caller's previous
# unknown-lookup behavior via LookupUnavailableError or surfaces the
# plugin's own error as a real LookupError).
#
# The dispatch specs here require the controller python3 to import the
# `Ansible` package (the plugin file itself imports LookupBase at
# its top level). On a controller without it, every dispatch degrades
# to kind "unavailable" - those cases assert exactly that degradation
# rather than skipping, so the suite is green either way.
private def ansible_importable : Bool
  python = Krikri::PythonLookupRunner.python_executable
  return false unless python
  status = Process.run(python, ["-c", "from ansible.plugins.lookup import LookupBase"],
    output: Process::Redirect::Close, error: Process::Redirect::Close)
  status.success?
end

private def write_lookup_plugin(dir : String, name : String, content : String) : String
  lib_dir = File.join(dir, "lookup_plugins")
  Dir.mkdir_p(lib_dir)
  path = File.join(lib_dir, name)
  File.write(path, content)
  path
end

describe Krikri::PythonLookupRunner do
  it "fails hashi_vault with ansible's load error when the controller python lacks hvac" do
    dir = File.join(Dir.tempdir, "krikri-hvac-spec-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(dir)
    fake = File.join(dir, "python3")
    File.write(fake, "#!/bin/sh\nexit 1\n")
    File.chmod(fake, 0o755)
    message = Krikri::PythonLookupRunner.hashi_vault_load_failure("hashi_vault", fake)
    message.to_s.must_match(/\AThe lookup plugin 'hashi_vault' failed to load: Failed to import the required Python library \(hvac\) on .+'s Python #{Regex.escape(fake)}\./)
    Krikri::PythonLookupRunner.hashi_vault_load_failure("file", fake).must_be_nil
    FileUtils.rm_r(dir)
  end

  # ---- plugin load, ahead of the lookup terms (issue #2496) ----

  # ansible's lookup() asks its plugin loader for the plugin - which
  # IMPORTS the file - before it templates the terms, so a term that is
  # an undefined variable never wins over a plugin that cannot load.
  it "reports a plugin file's bare import failure, unchained" do
    role = PluginSpecHelper.tmp_path("pylookup-load-bare-import")
    source = write_lookup_plugin(role, "badimport.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase
      import krikri_no_such_module

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return []
      PYTHON

    error = Krikri::PythonLookupRunner.load_error("badimport", source)
    flunk("expected the plugin file to fail loading") unless error
    error.message
      .must_equal("The lookup plugin 'badimport' failed to load: No module named 'krikri_no_such_module'")
    # The bare ImportError has no cause for ansible's Display to walk, so
    # its reason stays inline on the params stanza - see
    # Executor#resolving_value_error.
    error.chained?.must_equal(false)
  end

  it "marks a plugin's wrapped load failure as chained" do
    role = PluginSpecHelper.tmp_path("pylookup-load-wrapped")
    # community.hashi_vault's own idiom: an ImportError subclass carrying
    # ansible's missing_required_lib text, raised from inside the `except`
    # ImportError block, which ansible's Display walks as one more stanza.
    source = write_lookup_plugin(role, "wrapped.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase


      class MissingLib(ImportError):
          def __init__(self, error, msg):
              super().__init__(error)
              self.msg = msg
              self.error = error


      try:
          import krikri_no_such_module
      except ImportError as e:
          raise MissingLib(error=str(e), msg='Failed to import the required Python library (krikri).')


      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return []
      PYTHON

    error = Krikri::PythonLookupRunner.load_error("wrapped", source)
    flunk("expected the plugin file to fail loading") unless error
    error.message
      .must_equal("The lookup plugin 'wrapped' failed to load: Failed to import the required Python library (krikri).")
    error.chained?.must_equal(true)
  end

  it "answers nil for a plugin that loads cleanly" do
    role = PluginSpecHelper.tmp_path("pylookup-load-clean")
    source = write_lookup_plugin(role, "clean.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return []
      PYTHON

    Krikri::PythonLookupRunner.load_error("clean", source).must_be_nil
  end

  # ---- source resolution ----

  it "finds a role-private lookup plugin" do
    role = File.join(Dir.tempdir, "krikri-pylookup-spec-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(role)
    path = write_lookup_plugin(role, "mylookup.py", "# test plugin")
    Krikri::PythonLookupRunner.find_source("mylookup", role, nil).must_equal(path)
    FileUtils.rm_r(role)
  end

  it "finds a playbook-adjacent lookup plugin" do
    pb = File.join(Dir.tempdir, "krikri-pylookup-spec-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(pb)
    path = write_lookup_plugin(pb, "mylookup.py", "# test plugin")
    Krikri::PythonLookupRunner.find_source("mylookup", nil, pb).must_equal(path)
    FileUtils.rm_r(pb)
  end

  it "prefers the role's own lookup_plugins/ over the playbook-adjacent one" do
    role = File.join(Dir.tempdir, "krikri-pylookup-spec-#{Random.rand(1_000_000)}")
    pb = File.join(Dir.tempdir, "krikri-pylookup-spec-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(role)
    Dir.mkdir_p(pb)
    role_path = write_lookup_plugin(role, "both.py", "# role")
    write_lookup_plugin(pb, "both.py", "# playbook")
    Krikri::PythonLookupRunner.find_source("both", role, pb).must_equal(role_path)
    FileUtils.rm_r(role)
    FileUtils.rm_r(pb)
  end

  it "returns nil when no lookup_plugins source exists" do
    pb = File.join(Dir.tempdir, "krikri-pylookup-spec-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(pb)
    Krikri::PythonLookupRunner.find_source("no_such_lookup_xyz", nil, pb).must_be_nil
    FileUtils.rm_r(pb)
  end

  it "finds a collection FQCN lookup plugin in a playbook-adjacent collection" do
    pb = PluginSpecHelper.tmp_path("pylookup-collection-fqcn")
    plugin = File.join(pb, "collections", "ansible_collections", "acme", "demos",
      "plugins", "lookup", "echo.py")
    FileUtils.mkdir_p(File.dirname(plugin))
    File.write(plugin, "# collection lookup plugin")
    Krikri::PythonLookupRunner.find_source("acme.demos.echo", nil, pb).must_equal(plugin)
  end

  it "finds a bare lookup name redirected to its collection plugin" do
    pb = PluginSpecHelper.tmp_path("pylookup-collection-bare-redirect")
    plugin = File.join(pb, "collections", "ansible_collections", "community", "general",
      "plugins", "lookup", "dig.py")
    FileUtils.mkdir_p(File.dirname(plugin))
    File.write(plugin, "# redirected collection lookup plugin")
    Krikri::PythonLookupRunner.find_source("dig", nil, pb).must_equal(plugin)
  end

  it "finds a lookup plugin in a loaded dependency role's registered lookup_plugins/ root" do
    # Ansible's add_all_plugin_dirs puts a meta dependency's
    # lookup_plugins/ on the search path for the rest of the run
    # (gzm55.local_id_plugin's `id` serving
    # gzm55.local_ssh_known_hosts, issue #519), so find_source consults
    # the loaded-role registry when neither the current role nor the
    # playbook dir ships the name.
    root = PluginSpecHelper.tmp_path("pylookup-dependency-root")
    dep_role = File.join(root, "dep_role")
    path = write_lookup_plugin(dep_role, "mylookup.py", "# dependency role plugin")
    Krikri::PythonFilterRunner.register_role_plugin_roots(dep_role)
    begin
      Krikri::PythonLookupRunner.find_source("mylookup", nil, nil).must_equal(path)
      # the current role's own lookup_plugins/ still wins over the
      # registry (nearest-first, like PythonFilterRunner#find_sources)
      own_role = File.join(root, "own_role")
      own_path = write_lookup_plugin(own_role, "mylookup.py", "# own role plugin")
      Krikri::PythonLookupRunner.find_source("mylookup", own_role, nil).must_equal(own_path)
    ensure
      Krikri::PythonFilterRunner.unregister_role_plugin_roots_under(root)
    end
    FileUtils.rm_r(root)
  end

  it "ignores plugin stdout noise before the wrapper response (issue #3554)" do
    role = PluginSpecHelper.tmp_path("pylookup-stdout-noise")
    source = write_lookup_plugin(role, "noisy.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              print("noise before the wrapper response")
              return ["ok"]
      PYTHON
    outcome = Krikri::PythonLookupRunner.call_lookup_result("noisy", source,
      [JSON::Any.new("x")], {} of String => JSON::Any, {} of String => JSON::Any)
    outcome.value.to_json.must_equal("[\"ok\"]")
  end

  # ---- dispatch ----

  it "round-trips a custom lookup plugin's run(terms, variables, **kwargs) result" do
    role = File.join(Dir.tempdir, "krikri-pylookup-spec-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(role)
    source = write_lookup_plugin(role, "mylookup.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              prefix = kwargs.get('prefix', '')
              omit = variables.get('omit')
              return [prefix + str(t) + (omit or '') for t in self._flatten(terms)]
      PYTHON

    variables = Hash(String, JSON::Any).new
    variables["omit"] = JSON::Any.new(Krikri::OMIT_SENTINEL)
    terms = [JSON::Any.new(["a", "b"].map { |entry| JSON::Any.new(entry) })]
    kwargs = {"prefix" => JSON::Any.new("x-")}

    begin
      result = Krikri::PythonLookupRunner.call_lookup("mylookup", source, terms, variables, kwargs)
      result.as_a.map(&.as_s).must_equal(["x-a#{Krikri::OMIT_SENTINEL}", "x-b#{Krikri::OMIT_SENTINEL}"])
    rescue ex : Krikri::PythonLookupRunner::LookupUnavailableError
      # Controller python3 cannot import the ansible package at all -
      # the whole mechanism degrades to the caller's previous
      # unknown-lookup behavior; assert exactly that.
      ex.kind.must_equal("unavailable")
      ex.unavailable?.must_equal(true)
    end
    FileUtils.rm_r(role)
  end

  # ansible's templating layer accepts only a Sequence from a lookup
  # plugin and fails the task with the value's own type otherwise; the
  # JSON-transported value cannot carry that (a set arrives as list), so
  # the wrapper reports it alongside - the callers turn it into the same
  # error real prints.
  it "reports whether the plugin's result was a Sequence and its Python type" do
    return unless ansible_importable

    role = File.join(Dir.tempdir, "krikri-pylookup-spec-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(role)
    source = write_lookup_plugin(role, "scalar.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return 'undefined'
      PYTHON
    set_source = write_lookup_plugin(role, "asets.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return {'a'}
      PYTHON
    list_source = write_lookup_plugin(role, "alist.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return ['a']
      PYTHON

    variables = Hash(String, JSON::Any).new
    kwargs = Hash(String, JSON::Any).new
    scalar = Krikri::PythonLookupRunner.call_lookup_result("scalar", source,
      [] of JSON::Any, variables, kwargs)
    scalar.sequence.must_equal(false)
    scalar.type_repr.must_equal("<class 'str'>")
    scalar.value.as_s.must_equal("undefined")
    # A set is not a Sequence either, and must not be mistaken for the
    # list its JSON serialization looks like.
    set = Krikri::PythonLookupRunner.call_lookup_result("asets", set_source,
      [] of JSON::Any, variables, kwargs)
    set.sequence.must_equal(false)
    set.type_repr.must_equal("<class 'set'>")
    Krikri::PythonLookupRunner.call_lookup_result("alist", list_source,
      [] of JSON::Any, variables, kwargs).sequence.must_equal(true)
    FileUtils.rm_r(role)
  end

  it "surfaces an exception inside the plugin's run() as a real LookupError" do
    return unless ansible_importable

    role = File.join(Dir.tempdir, "krikri-pylookup-spec-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(role)
    source = write_lookup_plugin(role, "boom.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase
      from ansible.errors import AnsibleError

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              raise AnsibleError('exploding on purpose')
      PYTHON

    empty_vars = Hash(String, JSON::Any).new
    empty_kwargs = Hash(String, JSON::Any).new
    assert_raises_message(Krikri::PythonLookupRunner::LookupError, /exploding on purpose/) do
      Krikri::PythonLookupRunner.call_lookup("boom", source, [] of JSON::Any,
        empty_vars, empty_kwargs)
    end
    FileUtils.rm_r(role)
  end

  it "words a plugin's run() failure as ansible does, without the exception class name" do
    return unless ansible_importable

    role = File.join(Dir.tempdir, "krikri-pylookup-spec-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(role)
    raising = write_lookup_plugin(role, "rage.py", <<-PYTHON)
      from ansible.errors import AnsibleError
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              raise AnsibleError('kpg lookup exploded')
      PYTHON
    mute = write_lookup_plugin(role, "mute.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              raise Exception()
      PYTHON

    begin
      ex = assert_raises(Krikri::PythonLookupRunner::LookupError) do
        Krikri::PythonLookupRunner.call_lookup("rage", raising, [] of JSON::Any,
          empty_vars, empty_kwargs)
      end
      ex.message.must_equal("The lookup plugin 'rage' failed: kpg lookup exploded")
      ex = assert_raises(Krikri::PythonLookupRunner::LookupError) do
        Krikri::PythonLookupRunner.call_lookup("mute", mute, [] of JSON::Any,
          empty_vars, empty_kwargs)
      end
      ex.message.must_equal("The lookup plugin 'mute' failed.")
    ensure
      FileUtils.rm_r(role)
    end
  end

  private def empty_vars
    Hash(String, JSON::Any).new
  end

  private def empty_kwargs
    Hash(String, JSON::Any).new
  end

  it "reports kind not_found when the file has no LookupModule subclassing LookupBase" do
    return unless ansible_importable

    role = File.join(Dir.tempdir, "krikri-pylookup-spec-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(role)
    source = write_lookup_plugin(role, "wrongclass.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      class NotALookup(LookupBase):
          pass
      PYTHON

    begin
      Krikri::PythonLookupRunner.call_lookup("wrongclass", source, [] of JSON::Any,
        empty_vars, empty_kwargs)
      raise "expected LookupUnavailableError"
    rescue ex : Krikri::PythonLookupRunner::LookupUnavailableError
      ex.kind.must_equal("not_found")
    end
    FileUtils.rm_r(role)
  end

  it "reports a plugin file with a syntax error as a plugin error, not an unknown lookup" do
    return unless ansible_importable

    role = File.join(Dir.tempdir, "krikri-pylookup-spec-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(role)
    source = write_lookup_plugin(role, "syntax.py", "this is not python (")

    begin
      Krikri::PythonLookupRunner.call_lookup("syntax", source, [] of JSON::Any,
        empty_vars, empty_kwargs)
      raise "expected LookupError"
    rescue ex : Krikri::PythonLookupRunner::LookupUnavailableError
      # A file that cannot even be imported is the plugin's own
      # breakage - Ansible fails the task; this runner reports it
      # as kind "error" (only the mechanism being absent degrades).
      ex.kind.must_equal("error")
      ex.unavailable?.must_equal(false)
    rescue ex : Krikri::PythonLookupRunner::LookupError
      # acceptable shape - the dispatched failure surfaced
      ex.message.wont_be_nil
    end
    FileUtils.rm_r(role)
  end

  # Integers wider than Int64 (issue #695): the wrapper's stdout is
  # parsed bigint-aware, so a lookup returning Python ints that do not
  # fit Int64 arrives as BIGINT_SENTINEL_PREFIX-marked strings (the same
  # carrier every renderer already prints unquoted) instead of the whole
  # result silently becoming nil on JSON.parse's "Invalid Int64".
  it "carries wide integers a lookup returns as marked bigints" do
    return unless ansible_importable

    role = File.join(Dir.tempdir, "krikri-pylookup-spec-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(role)
    source = write_lookup_plugin(role, "bigint.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return [2 ** 200, {"neg": -(2 ** 70)}, "1606938044258990275541962092341162602522202993782792835301376"]
      PYTHON

    begin
      result = Krikri::PythonLookupRunner.call_lookup("bigint", source, [] of JSON::Any,
        empty_vars, empty_kwargs)
      # The int: a marked string carrying the exact bare digits.
      Krikri.bigint_digits(result.as_a[0]).must_equal((BigInt.new(2) ** 200).to_s)
      # Nested inside a dict too.
      Krikri.bigint_digits(result.as_a[1].as_h["neg"]).must_equal((-(BigInt.new(2) ** 70)).to_s)
      # A genuine STRING that merely looks like digits stays a string,
      # never promoted to a bigint.
      result.as_a[2].as_s.must_equal("1606938044258990275541962092341162602522202993782792835301376")
      Krikri.bigint_digits(result.as_a[2]).must_be_nil
    rescue ex : Krikri::PythonLookupRunner::LookupUnavailableError
      ex.unavailable?.must_equal(true)
    end
    FileUtils.rm_r(role)
  end

  # Round-trip: a marked wide int passed back as a lookup TERM must
  # reach the plugin's run() as a real Python int - under ansible the
  # term IS an int, and `terms[0] + 1` on a string would raise.
  it "hands a marked wide integer term to the lookup as a real Python int" do
    return unless ansible_importable

    role = File.join(Dir.tempdir, "krikri-pylookup-spec-#{Random.rand(1_000_000)}")
    Dir.mkdir_p(role)
    source = write_lookup_plugin(role, "plusone.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return [terms[0] + 1, type(terms[0]).__name__]
      PYTHON

    begin
      terms = [JSON::Any.new(Krikri.bigint_sentinel((BigInt.new(2) ** 200).to_s))]
      result = Krikri::PythonLookupRunner.call_lookup("plusone", source, terms,
        empty_vars, empty_kwargs)
      Krikri.bigint_digits(result.as_a[0]).must_equal(((BigInt.new(2) ** 200) + 1).to_s)
      result.as_a[1].as_s.must_equal("int")
    rescue ex : Krikri::PythonLookupRunner::LookupUnavailableError
      ex.unavailable?.must_equal(true)
    end
    FileUtils.rm_r(role)
  end
end

# Issue #705: a spawn failure (fork/exec hiccup, fd exhaustion) is
# distinguishable since #704 - the runner must carry its text into the
# eventual failure instead of the bare-rescue nil that surfaced only as
# "is python3 available?". The KRIKRI_TEST_FORCE_PYTHON_SPAWN_FAILURE
# hook names a counter file: while it holds a positive integer, each
# python3 spawn attempt consumes one count and fails with a simulated
# environment-level spawn error.
describe "PythonLookupRunner spawn failure reporting (#705)" do
  exclusive! # ENV hook + warning-sink swap are process-wide

  it "surfaces a wrapper spawn failure as an unavailable lookup carrying the spawn text" do
    role = File.join(Dir.tempdir, "krikri-pylookup-spec-#{Random.rand(1_000_000)}")
    path = write_lookup_plugin(role, "mylookup.py", "# test plugin")
    counter = File.join(role, "spawn-counter")
    File.write(counter, "999")

    ENV["KRIKRI_TEST_FORCE_PYTHON_SPAWN_FAILURE"] = counter
    empty_vars = Hash(String, JSON::Any).new
    begin
      ex = assert_raises(Krikri::PythonLookupRunner::LookupUnavailableError) do
        Krikri::PythonLookupRunner.call_lookup("mylookup", path, [] of JSON::Any,
          empty_vars, empty_vars)
      end
      # same unavailable-mechanism verdict as before - the caller keeps
      # its unknown-lookup fallback - only the text is now diagnosable
      ex.kind.must_equal("unavailable")
      ex.unavailable?.must_equal(true)
      ex.message.to_s.must_match(/Failed to spawn process/)
      ex.message.to_s.must_match(/simulated spawn failure/)
    ensure
      ENV["KRIKRI_TEST_FORCE_PYTHON_SPAWN_FAILURE"] = nil
      FileUtils.rm_r(role)
    end
  end

  it "puts the hvac probe's spawn failure on stderr and keeps its nil verdict" do
    counter = File.join(Dir.tempdir, "krikri-hvac-probe-counter-#{Random.rand(1_000_000)}")
    File.write(counter, "1")
    captured = IO::Memory.new
    previous = Krikri::PythonLookupRunner.warning_sink
    begin
      Krikri::PythonLookupRunner.warning_sink = captured
      ENV["KRIKRI_TEST_FORCE_PYTHON_SPAWN_FAILURE"] = counter
      Krikri::PythonLookupRunner.hashi_vault_load_failure("hashi_vault").must_be_nil
    ensure
      ENV["KRIKRI_TEST_FORCE_PYTHON_SPAWN_FAILURE"] = nil
      Krikri::PythonLookupRunner.warning_sink = previous
      File.delete(counter) if File.exists?(counter)
    end

    captured.to_s.must_match(/\[WARNING\]: Lookup plugin 'hashi_vault' availability probe failed/)
    captured.to_s.must_match(/simulated spawn failure/)
  end
end

# Issue #778: the search trees Ansible's own PluginLoader consults after
# the role/playbook directories - `ANSIBLE_LOOKUP_PLUGINS` (which
# REPLACES the defaults, live-verified vs ansible-playbook 2.19.11) and
# the default `~/.ansible/plugins/lookup` + `/usr/share/ansible/plugins/
# lookup` pair. Ignoring them made real ansible find a plugin krikri
# reported as "The lookup plugin 'X' was not found.".
describe "PythonLookupRunner configured lookup plugin roots (#778)" do
  # ENV["ANSIBLE_LOOKUP_PLUGINS"]/["HOME"] are process-wide and read
  # in-process here, so ENV_MUTEX is not enough (a non-serial test keeps
  # reading them - issue #1191): quiesce the process for the window.
  exclusive!

  it "finds a plugin under a directory named by ANSIBLE_LOOKUP_PLUGINS" do
    root = PluginSpecHelper.tmp_path("pylookup-env-root")
    path = write_lookup_plugin(File.join(root, "custom_lookups"), "envlookup.py",
      "# env-configured plugin")
    plugin_dir = File.dirname(path)
    previous = ENV["ANSIBLE_LOOKUP_PLUGINS"]?
    begin
      ENV["ANSIBLE_LOOKUP_PLUGINS"] = plugin_dir
      Krikri::PythonLookupRunner.find_source("envlookup", nil, nil).must_equal(path)
    ensure
      previous ? (ENV["ANSIBLE_LOOKUP_PLUGINS"] = previous) : ENV.delete("ANSIBLE_LOOKUP_PLUGINS")
      FileUtils.rm_r(root)
    end
  end

  it "treats ANSIBLE_LOOKUP_PLUGINS as a PATH-style list and replaces the defaults" do
    root = PluginSpecHelper.tmp_path("pylookup-env-list")
    first = File.join(root, "one")
    second_path = write_lookup_plugin(File.join(root, "two"), "secondlookup.py",
      "# second entry")
    second = File.dirname(second_path)
    home = File.join(root, "home")
    write_lookup_plugin(File.join(home, ".ansible", "plugins", "lookup"),
      "homelookup.py", "# user dir plugin")
    previous_env = ENV["ANSIBLE_LOOKUP_PLUGINS"]?
    previous_home = ENV["HOME"]?
    begin
      ENV["ANSIBLE_LOOKUP_PLUGINS"] = "#{first}:#{second}"
      ENV["HOME"] = home
      # both list entries are searched...
      Krikri::PythonLookupRunner.find_source("secondlookup", nil, nil).must_equal(second_path)
      # ...and the env var REPLACES ~/.ansible/plugins/lookup, as in ansible
      Krikri::PythonLookupRunner.find_source("homelookup", nil, nil).must_be_nil
    ensure
      previous_env ? (ENV["ANSIBLE_LOOKUP_PLUGINS"] = previous_env) : ENV.delete("ANSIBLE_LOOKUP_PLUGINS")
      previous_home ? (ENV["HOME"] = previous_home) : ENV.delete("HOME")
      FileUtils.rm_r(root)
    end
  end

  it "expands a ~ entry in ANSIBLE_LOOKUP_PLUGINS like ansible's pathlist settings" do
    root = PluginSpecHelper.tmp_path("pylookup-env-tilde")
    home = File.join(root, "home")
    path = write_lookup_plugin(File.join(home, "mylookups"), "tildelookup.py", "# tilde entry")
    previous_env = ENV["ANSIBLE_LOOKUP_PLUGINS"]?
    previous_home = ENV["HOME"]?
    begin
      ENV["HOME"] = home
      ENV["ANSIBLE_LOOKUP_PLUGINS"] = "~/mylookups/#{File.basename(File.dirname(path))}"
      Krikri::PythonLookupRunner.find_source("tildelookup", nil, nil).must_equal(path)
    ensure
      previous_env ? (ENV["ANSIBLE_LOOKUP_PLUGINS"] = previous_env) : ENV.delete("ANSIBLE_LOOKUP_PLUGINS")
      previous_home ? (ENV["HOME"] = previous_home) : ENV.delete("HOME")
      FileUtils.rm_r(root)
    end
  end

  it "falls back to ~/.ansible/plugins/lookup and the system dir when unset" do
    previous = ENV["ANSIBLE_LOOKUP_PLUGINS"]?
    begin
      ENV.delete("ANSIBLE_LOOKUP_PLUGINS")
      roots = Krikri::PythonLookupRunner.configured_roots
      home = ENV["HOME"]? || ENV["USERPROFILE"]?
      roots.includes?(File.join(home, ".ansible", "plugins", "lookup")).must_equal(true) if home
      roots.includes?("/usr/share/ansible/plugins/lookup").must_equal(true)
    ensure
      ENV["ANSIBLE_LOOKUP_PLUGINS"] = previous if previous
    end
  end
end

# Ansible's own plugin loader registers a plugin's DOCUMENTATION options
# with its config manager and sets `_load_name`, and hands the plugin a
# real DataLoader. Custom lookups use both (`self.set_options(...)` /
# `self.get_option(...)` is the standard way to read a plugin option;
# `self._loader.path_dwim_relative` backs find_file_in_search_path), so
# the wrapper reproduces them - without it a perfectly ordinary custom
# lookup failed with `KeyError: ` (issue #778's follow-up sweep).
describe "PythonLookupRunner plugin loader fidelity (#778)" do
  it "supports set_options()/get_option() driven by the plugin's DOCUMENTATION" do
    return unless ansible_importable

    root = PluginSpecHelper.tmp_path("pylookup-set-options")
    source = write_lookup_plugin(root, "opts.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      DOCUMENTATION = """
      name: opts
      short_description: reads an option through ansible's config manager
      options:
        prefix:
          description: prefix
          default: "P-"
      """

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              self.set_options(var_options=variables, direct=kwargs)
              prefix = self.get_option("prefix")
              return [prefix + str(t) for t in terms]
      PYTHON

    empty = {} of String => JSON::Any
    result = Krikri::PythonLookupRunner.call_lookup("opts", source,
      [JSON::Any.new("a"), JSON::Any.new("b")], empty, empty)
    result.as_a.map(&.as_s).must_equal(["P-a", "P-b"])

    # a `direct=` override still wins, exactly like ansible's precedence
    result = Krikri::PythonLookupRunner.call_lookup("opts", source,
      [JSON::Any.new("a")], empty, {"prefix" => JSON::Any.new("x-")})
    result.as_a.map(&.as_s).must_equal(["x-a"])
    FileUtils.rm_r(root)
  end

  it "hands the plugin a real DataLoader for self._loader" do
    return unless ansible_importable

    root = PluginSpecHelper.tmp_path("pylookup-dataloader")
    source = write_lookup_plugin(root, "ldr.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return [type(self._loader).__name__]
      PYTHON

    empty = {} of String => JSON::Any
    result = Krikri::PythonLookupRunner.call_lookup("ldr", source,
      [] of JSON::Any, empty, empty)
    result.as_a.map(&.as_s).must_equal(["DataLoader"])
    FileUtils.rm_r(root)
  end
end

# A krikri-only controller: python3 exists but the `ansible` package does
# not, which is the normal krikri deployment while real ansible-playbook
# always carries its own package. Refusing to load there made kpg's
# rpm_key rows return null from krikri where real returned the plugin's
# values (issue #1509), so the wrapper stands in for the ansible surface
# a lookup plugin imports.
private def python_lookup_without_ansible_path : String
  dir = PluginSpecHelper.tmp_path("pylookup-no-ansible")
  FileUtils.rm_rf(dir)
  FileUtils.mkdir_p(dir)
  interpreter = File.join(dir, "python3")
  # -S drops site-packages, so this interpreter cannot import ansible even
  # on a host that has it; PATH carries nothing else, so ControllerPython's
  # ansible-capable retry has no candidate either.
  File.write(interpreter, "#!/bin/sh\nexec /usr/bin/python3 -S \"$@\"\n")
  File.chmod(interpreter, 0o755)
  dir
end

describe "PythonLookupRunner without ansible installed (#1509)" do
  exclusive! # ENV["PATH"] is process-wide

  it "runs a plugin that only subclasses LookupBase through the built-in stand-in" do
    dir = python_lookup_without_ansible_path
    source = write_lookup_plugin(File.join(dir, "pb"), "shimlist.py", <<-PYTHON)
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return ['kpg-a', 'kpg-b']
      PYTHON
    previous = ENV["PATH"]?
    begin
      ENV["PATH"] = dir
      empty = {} of String => JSON::Any
      result = Krikri::PythonLookupRunner.call_lookup("shimlist", source,
        [] of JSON::Any, empty, empty)
      result.as_a.map(&.as_s).must_equal(["kpg-a", "kpg-b"])
    ensure
      previous ? (ENV["PATH"] = previous) : ENV.delete("PATH")
      FileUtils.rm_rf(dir)
    end
  end

  it "keeps a plugin's own AnsibleError a dispatched failure, not a degradation" do
    dir = python_lookup_without_ansible_path
    source = write_lookup_plugin(File.join(dir, "pb"), "shimraise.py", <<-PYTHON)
      from ansible.errors import AnsibleError
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              raise AnsibleError('kpg lookup exploded')
      PYTHON
    previous = ENV["PATH"]?
    begin
      ENV["PATH"] = dir
      empty = {} of String => JSON::Any
      ex = assert_raises(Krikri::PythonLookupRunner::LookupUnavailableError) do
        Krikri::PythonLookupRunner.call_lookup("shimraise", source,
          [] of JSON::Any, empty, empty)
      end
      # ansible reports only the exception's own message, no class name
      ex.kind.must_equal("error")
      ex.unavailable?.must_equal(false)
      ex.message.to_s.must_equal("The lookup plugin 'shimraise' failed: kpg lookup exploded")
    ensure
      previous ? (ENV["PATH"] = previous) : ENV.delete("PATH")
      FileUtils.rm_rf(dir)
    end
  end

  it "still degrades a plugin needing more of ansible than the stand-in covers" do
    dir = python_lookup_without_ansible_path
    source = write_lookup_plugin(File.join(dir, "pb"), "shimdeep.py", <<-PYTHON)
      from ansible.module_utils.basic import AnsibleModule
      from ansible.plugins.lookup import LookupBase

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return ['never']
      PYTHON
    previous = ENV["PATH"]?
    begin
      ENV["PATH"] = dir
      empty = {} of String => JSON::Any
      ex = assert_raises(Krikri::PythonLookupRunner::LookupUnavailableError) do
        Krikri::PythonLookupRunner.call_lookup("shimdeep", source,
          [] of JSON::Any, empty, empty)
      end
      # the caller keeps its previous unknown-lookup behavior instead of
      # failing the task the way a genuinely broken plugin file would
      ex.kind.must_equal("unavailable")
      ex.unavailable?.must_equal(true)
    ensure
      previous ? (ENV["PATH"] = previous) : ENV.delete("PATH")
      FileUtils.rm_rf(dir)
    end
  end
end

# Issue #3548: a plugin FILE krikri resolves from one collection tree makes
# its `ansible_collections.<ns>.<coll>.plugins.module_utils` imports through
# the wrapper's sys.path, and real resolves those through the same ordered
# collection paths it resolved the plugin file from (configured
# COLLECTIONS_PATHS, then sys.path - user site-packages before the distro
# trees). The wrapper used to insert each root at sys.path[0] in payload
# order, which left the LAST root first, so a user-site copy's module_utils
# silently resolved from an older distro tree real never reaches.
describe "PythonLookupRunner wrapper keeps the collection root order (#3548)" do
  # ENV["ANSIBLE_COLLECTIONS_PATH"] is process-wide and the roots memo is
  # read in-process - quiesce the whole process for the window.
  exclusive!

  it "resolves a plugin's module_utils from the first collection root" do
    return unless ansible_importable

    root_a = PluginSpecHelper.tmp_path("pylookup-root-order-a")
    root_b = PluginSpecHelper.tmp_path("pylookup-root-order-b")
    [root_a, root_b].each do |root|
      Dir.mkdir_p(File.join(root, "ansible_collections", "korder", "ktest",
        "plugins", "module_utils"))
    end
    # The same module_utils file in BOTH trees, with a different answer in
    # each: whichever tree's copy the import resolves names its root.
    File.write(File.join(root_a, "ansible_collections", "korder", "ktest",
      "plugins", "module_utils", "which.py"), "WHERE = 'first-root'\n")
    File.write(File.join(root_b, "ansible_collections", "korder", "ktest",
      "plugins", "module_utils", "which.py"), "WHERE = 'second-root'\n")
    # The plugin FILE exists only in the first root - the second tree is
    # there purely to be wrongly preferred for the module_utils import.
    source = File.join(root_a, "ansible_collections", "korder", "ktest",
      "plugins", "lookup")
    Dir.mkdir_p(source)
    source = File.join(source, "first.py")
    File.write(source, <<-PYTHON)
      from ansible.plugins.lookup import LookupBase
      from ansible_collections.korder.ktest.plugins.module_utils.which import WHERE

      class LookupModule(LookupBase):
          def run(self, terms, variables=None, **kwargs):
              return [WHERE]
      PYTHON

    previous = ENV["ANSIBLE_COLLECTIONS_PATH"]?
    begin
      ENV["ANSIBLE_COLLECTIONS_PATH"] = "#{root_a}:#{root_b}"
      Krikri::CollectionIndex.reset!
      outcome = Krikri::PythonLookupRunner.call_lookup_result("first", source,
        [] of JSON::Any, {"omit" => JSON::Any.new("omit")} of String => JSON::Any,
        {} of String => JSON::Any)
      outcome.value.as_a.map(&.as_s).must_equal(["first-root"])
    ensure
      previous ? (ENV["ANSIBLE_COLLECTIONS_PATH"] = previous) : ENV.delete("ANSIBLE_COLLECTIONS_PATH")
      Krikri::CollectionIndex.reset!
      FileUtils.rm_r(root_a)
      FileUtils.rm_r(root_b)
    end
  end
end
