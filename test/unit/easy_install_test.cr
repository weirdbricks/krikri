require "../minitest_helper"
require "../../src/krikri/plugin_helpers/easy_install"

# Unit-tests the easy_install logic against real community.general
# 12.5.0 easy_install.py's own behavior (_get_easy_install's candidate
# order and opt_dirs, executable_arguments, the probe/install argv, and
# check_type_str conversions). Execution needs a real host with
# easy_install/virtualenv - the command shapes and probe semantics don't.
describe Krikri::PluginHelpers::EasyInstall do
  describe ".executable_arguments" do
    it "adds --upgrade for state=latest" do
      Krikri::PluginHelpers::EasyInstall.executable_arguments("latest").must_equal(["--upgrade"])
    end

    it "adds nothing for state=present" do
      Krikri::PluginHelpers::EasyInstall.executable_arguments("present").must_equal([] of String)
    end
  end

  describe ".candidate_basenames" do
    it "tries an explicit basename before the easy_install fallback" do
      Krikri::PluginHelpers::EasyInstall.candidate_basenames("easy_install-3.3")
        .must_equal(["easy_install-3.3", "easy_install"])
    end

    it "keeps an empty executable in the candidate list" do
      Krikri::PluginHelpers::EasyInstall.candidate_basenames("")
        .must_equal(["", "easy_install"])
    end

    it "does not search for an absolute executable" do
      Krikri::PluginHelpers::EasyInstall.candidate_basenames("/usr/bin/easy_install-3.3")
        .must_equal(["easy_install"])
    end
  end

  describe ".opt_dirs" do
    it "searches the virtualenv bin directory first" do
      Krikri::PluginHelpers::EasyInstall.opt_dirs("/webapps/myapp/venv")
        .must_equal(["/webapps/myapp/venv/bin"])
    end

    it "has no opt_dirs for a None virtualenv" do
      Krikri::PluginHelpers::EasyInstall.opt_dirs(nil).must_equal([] of String)
    end

    it "keeps the module's empty-string virtualenv quirk" do
      # _get_easy_install checks `env is None`, not truthiness, so `virtualenv: ""`
      # gives opt_dirs ["/bin"].
      Krikri::PluginHelpers::EasyInstall.opt_dirs("").must_equal(["/bin"])
    end
  end

  describe ".probe_argv" do
    it "appends --dry-run before the package name" do
      Krikri::PluginHelpers::EasyInstall.probe_argv("easy_install", ["--upgrade"], "pip")
        .must_equal(["easy_install", "--upgrade", "--dry-run", "pip"])
    end

    it "keeps an empty package name argument" do
      Krikri::PluginHelpers::EasyInstall.probe_argv("easy_install", [] of String, "")
        .must_equal(["easy_install", "--dry-run", ""])
    end
  end

  describe ".install_argv" do
    it "builds the real install invocation" do
      Krikri::PluginHelpers::EasyInstall.install_argv("easy_install", [] of String, "pip")
        .must_equal(["easy_install", "pip"])
      Krikri::PluginHelpers::EasyInstall.install_argv("easy_install", ["--upgrade"], "pip")
        .must_equal(["easy_install", "--upgrade", "pip"])
    end
  end

  describe ".installed?" do
    it "reports not installed when the dry-run says Downloading" do
      Krikri::PluginHelpers::EasyInstall.installed?("Downloading pip-24.0.tar.gz").must_equal(false)
    end

    it "reports installed when the dry-run finds nothing to download" do
      Krikri::PluginHelpers::EasyInstall.installed?("Best match: pip 24.0").must_equal(true)
    end
  end

  describe ".venv_create_command" do
    it "adds --system-site-packages when site_packages is on" do
      Krikri::PluginHelpers::EasyInstall.venv_create_command("/usr/bin/virtualenv", "/venv", true)
        .must_equal("/usr/bin/virtualenv /venv --system-site-packages")
    end

    it "creates a plain virtualenv otherwise" do
      Krikri::PluginHelpers::EasyInstall.venv_create_command("/usr/bin/pyvenv", "/opt/myenv", false)
        .must_equal("/usr/bin/pyvenv /opt/myenv")
    end
  end

  describe ".check_type_str" do
    it "turns None into the empty string" do
      Krikri::PluginHelpers::EasyInstall.check_type_str(JSON::Any.new(nil)).must_equal("")
    end

    it "uses Python str() spelling for scalars and repr for containers" do
      Krikri::PluginHelpers::EasyInstall.check_type_str(JSON::Any.new(42)).must_equal("42")
      Krikri::PluginHelpers::EasyInstall.check_type_str(JSON::Any.new(true)).must_equal("True")
      Krikri::PluginHelpers::EasyInstall.check_type_str(JSON.parse("[\"a\", \"b\"]")).must_equal("['a', 'b']")
      Krikri::PluginHelpers::EasyInstall.check_type_str(JSON.parse("{\"a\": 1}")).must_equal("{'a': 1}")
    end
  end
end
