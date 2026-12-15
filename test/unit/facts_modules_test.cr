require "../minitest_helper"
require "../../src/krikri/facts_modules"

# The gather_facts action's FACTS_MODULES resolution (issue #2898): the
# `ansible_facts_modules` variable outranks ANSIBLE_FACTS_MODULES, whose
# default is ['smart'], and `smart` is a sentinel replaced by the network
# OS's fact module or ansible.legacy.setup.
describe "facts modules resolution" do
  describe "with a configured list" do
    it "keeps the variable's list order and spelling" do
      vars = {"ansible_facts_modules" => JSON.parse(%(["second_facts", "first_facts"]))}
      Krikri::FactsModules.configured(vars).must_equal(["second_facts", "first_facts"])
    end

    it "splits a bare string on commas like ansible's list cast" do
      vars = {"ansible_facts_modules" => JSON::Any.new(" one_facts , 'two_facts' ")}
      Krikri::FactsModules.configured(vars).must_equal(["one_facts", "two_facts"])
    end
  end

  describe "without a configured list" do
    it "defaults to smart" do
      Krikri::FactsModules.configured({} of String => JSON::Any).must_equal(["smart"])
    end
  end

  # ENV is process-wide, so the env-layer cases run in a serial window.
  describe "with the environment layer" do
    serial!

    it "reads ANSIBLE_FACTS_MODULES when no variable is set" do
      previous = ENV["ANSIBLE_FACTS_MODULES"]?
      ENV["ANSIBLE_FACTS_MODULES"] = "env_facts"
      begin
        Krikri::FactsModules.configured({} of String => JSON::Any).must_equal(["env_facts"])
      ensure
        if previous
          ENV["ANSIBLE_FACTS_MODULES"] = previous
        else
          ENV.delete("ANSIBLE_FACTS_MODULES")
        end
      end
    end
  end

  describe "smart handling" do
    it "replaces smart with ansible.legacy.setup" do
      modules, error = Krikri::FactsModules.handle_smart(["smart"], {} of String => String, {} of String => JSON::Any)
      error.must_be_nil
      modules.must_equal(["ansible.legacy.setup"])
    end

    it "keeps a setup spelling already in the list" do
      modules, error = Krikri::FactsModules.handle_smart(
        ["bogus_facts_module", "smart", "ansible.builtin.setup"],
        {} of String => String,
        {} of String => JSON::Any)
      error.must_be_nil
      modules.must_equal(["bogus_facts_module", "ansible.builtin.setup"])
    end

    it "leaves a list without smart untouched" do
      modules, error = Krikri::FactsModules.handle_smart(
        ["ansible.builtin.setup"],
        {} of String => String,
        {} of String => JSON::Any)
      error.must_be_nil
      modules.must_equal(["ansible.builtin.setup"])
    end

    it "maps ansible_network_os onto CONNECTION_FACTS_MODULES" do
      vars = {"ansible_network_os" => JSON::Any.new("ios")}
      modules, error = Krikri::FactsModules.handle_smart(["smart"], {} of String => String, vars)
      error.must_be_nil
      modules.must_equal(["ansible.legacy.ios_facts"])
    end

    it "refuses an unmapped network OS when smart was the only module" do
      vars = {"ansible_network_os" => JSON::Any.new("nosuchos")}
      _, error = Krikri::FactsModules.handle_smart(["smart"], {} of String => String, vars)
      error.must_equal("No fact modules available and we could not find a fact module for your network OS (nosuchos), try setting one via the `FACTS_MODULES` configuration.")
    end
  end

  describe "module resolution" do
    it "fails a name no module path answers" do
      vars = {"ansible_facts_modules" => JSON.parse(%(["bogus_facts_module"]))}
      modules, error = Krikri::FactsModules.resolve({} of String => String, vars, nil, nil)
      modules.must_equal(["bogus_facts_module"])
      error.must_equal("The module bogus_facts_module was not found in configured module paths")
    end

    it "fails the first missing name in list order" do
      vars = {"ansible_facts_modules" => JSON.parse(%(["smart", "bogus_facts_module"]))}
      modules, error = Krikri::FactsModules.resolve({} of String => String, vars, nil, nil)
      modules.must_equal(["bogus_facts_module", "ansible.legacy.setup"])
      error.must_equal("The module bogus_facts_module was not found in configured module paths")
    end

    it "accepts every setup spelling" do
      vars = {"ansible_facts_modules" => JSON.parse(%(["ansible.builtin.setup", "ansible.legacy.setup", "setup"]))}
      modules, error = Krikri::FactsModules.resolve({} of String => String, vars, nil, nil)
      modules.must_equal(["ansible.builtin.setup", "ansible.legacy.setup", "setup"])
      error.must_be_nil
    end

    it "accepts a module this engine implements" do
      vars = {"ansible_facts_modules" => JSON.parse(%(["ansible.builtin.package_facts"]))}
      modules, error = Krikri::FactsModules.resolve({} of String => String, vars, nil, nil)
      modules.must_equal(["ansible.builtin.package_facts"])
      error.must_be_nil
    end

    it "accepts a module a role's library/ ships" do
      dir = PluginSpecHelper.tmp_path("facts-modules-unit-#{Random::Secure.hex(4)}")
      Dir.mkdir_p(File.join(dir, "library"))
      File.write(File.join(dir, "library", "role_facts.py"), "")
      vars = {"ansible_facts_modules" => JSON.parse(%(["role_facts"]))}
      modules, error = Krikri::FactsModules.resolve({} of String => String, vars, dir, nil)
      modules.must_equal(["role_facts"])
      error.must_be_nil
    end
  end
end
