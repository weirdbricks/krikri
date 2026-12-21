require "../minitest_helper"
require "../../src/krikri/plugin_helpers/sefcontext_commands"

# Unit-tests the semanage output parsing / command construction against
# real community.general.sefcontext's own behavior (read from its
# source) - the plugin's execution paths need a real SELinux policy
# store, the parsing and argv shapes don't.
describe Krikri::PluginHelpers::SefcontextCommands do
  describe ".parse_listing" do
    it "parses target/ftype/context columns past the header" do
      listing = "SELinux fcontext       Type            Context
/                      all files       system_u:object_r:root_t:s0
/srv/git_repos(/.*)?   all files       system_u:object_r:httpd_sys_rw_content_t:s0
/var/run               directory       system_u:object_r:var_run_t:s0
"
      records = Krikri::PluginHelpers::SefcontextCommands.parse_listing(listing)
      records.size.must_equal(3)
      records[0].target.must_equal("/")
      records[0].ftype_str.must_equal("all files")
      records[1].target.must_equal("/srv/git_repos(/.*)?")
      records[1].context.must_equal("system_u:object_r:httpd_sys_rw_content_t:s0")
      records[2].ftype_str.must_equal("directory")
    end

    it "keeps the <<None>> context verbatim" do
      listing = "/x   all files   <<None>>\n"
      records = Krikri::PluginHelpers::SefcontextCommands.parse_listing(listing)
      records[0].context.must_equal("<<None>>")
    end
  end

  describe ".parse_equivalences" do
    it "parses target = substitute lines" do
      listing2 = "/srv/containers = /var/lib/containers\n/other = /elsewhere\n"
      result = Krikri::PluginHelpers::SefcontextCommands.parse_equivalences(listing2)
      result["/srv/containers"].must_equal("/var/lib/containers")
      result["/other"].must_equal("/elsewhere")
    end
  end

  describe ".add_command / .modify_command" do
    it "builds an add with defaults for ftype a (no -f flag)" do
      cmd = Krikri::PluginHelpers::SefcontextCommands.add_command("/srv/git_repos(/.*)?", "httpd_sys_rw_content_t", "a", "system_u", "s0")
      cmd.must_equal(["semanage", "fcontext", "-a", "-t", "httpd_sys_rw_content_t", "-s", "system_u", "-r", "s0",
                      "/srv/git_repos(/.*)?"])
    end

    it "maps ftype f to the -- flag" do
      cmd = Krikri::PluginHelpers::SefcontextCommands.modify_command("/x", "type_t", "f", "system_u", "s0")
      cmd.must_equal(["semanage", "fcontext", "-m", "-t", "type_t", "-s", "system_u", "-r", "s0", "-f", "--", "/x"])
    end
  end

  describe ".delete_command" do
    it "carries the ftype flag for non-all-file deletes" do
      Krikri::PluginHelpers::SefcontextCommands.delete_command("/x", "d")
        .must_equal(["semanage", "fcontext", "-d", "-f", "d", "/x"])
      Krikri::PluginHelpers::SefcontextCommands.delete_command("/x", "a")
        .must_equal(["semanage", "fcontext", "-d", "/x"])
    end
  end

  describe ".add_equal_command" do
    it "uses -a for a new equivalence and -m to rewrite one" do
      Krikri::PluginHelpers::SefcontextCommands.add_equal_command("/srv/containers", "/var/lib/containers", false)
        .must_equal(["semanage", "fcontext", "-a", "-e", "/var/lib/containers", "/srv/containers"])
      Krikri::PluginHelpers::SefcontextCommands.add_equal_command("/srv/containers", "/var/lib/containers", true)
        .must_equal(["semanage", "fcontext", "-m", "-e", "/var/lib/containers", "/srv/containers"])
    end
  end

  # semanage(8)'s delete syntax for a path equivalence is
  # `--delete (-t TYPE -f FTYPE | -e TARGET_PATH) FILE_SPEC`; the bare -d
  # form deletes a file-context mapping instead.
  describe ".delete_equal_command" do
    it "deletes an equivalence with -d -e substitute target" do
      Krikri::PluginHelpers::SefcontextCommands.delete_equal_command("/srv/containers", "/var/lib/containers")
        .must_equal(["semanage", "fcontext", "-d", "-e", "/var/lib/containers", "/srv/containers"])
    end
  end

  # reload: false maps to seobject.set_reload(False), the CLI's -N
  # (--noreload) on mutating commands.
  describe "reload false -N flag" do
    it "prefixes every mutating command with -N" do
      Krikri::PluginHelpers::SefcontextCommands.add_command("/x", "t", "a", "system_u", "s0", true)
        .must_equal(["semanage", "fcontext", "-N", "-a", "-t", "t", "-s", "system_u", "-r", "s0", "/x"])
      Krikri::PluginHelpers::SefcontextCommands.modify_command("/x", "t", "d", "u", "s1", true)
        .must_equal(["semanage", "fcontext", "-N", "-m", "-t", "t", "-s", "u", "-r", "s1", "-f", "d", "/x"])
      Krikri::PluginHelpers::SefcontextCommands.delete_command("/x", "a", true)
        .must_equal(["semanage", "fcontext", "-N", "-d", "/x"])
      Krikri::PluginHelpers::SefcontextCommands.add_equal_command("/x", "/y", false, true)
        .must_equal(["semanage", "fcontext", "-N", "-a", "-e", "/y", "/x"])
      Krikri::PluginHelpers::SefcontextCommands.delete_equal_command("/x", "/y", true)
        .must_equal(["semanage", "fcontext", "-N", "-d", "-e", "/y", "/x"])
    end
  end

  # The module's diff_mode prepared blocks (live-verified against
  # community.general's sefcontext.py in --check --diff): the branch
  # titles, the six-space column padding, and the raw ftype letter.
  describe "prepared diff blocks" do
    it "spells the substitution branches as the module does" do
      Krikri::PluginHelpers::SefcontextCommands.add_substitution_diff("defaub", "nmgmed")
        .must_equal("# Addition to semanage file context path substitutions\n+defaub = nmgmed\n")
      Krikri::PluginHelpers::SefcontextCommands.change_substitution_diff("defaub", "oldsub", "nmgmed")
        .must_equal("# Change to semanage file context path substitutions\n-defaub = oldsub\n+defaub = nmgmed\n")
      Krikri::PluginHelpers::SefcontextCommands.delete_substitution_diff("defaub", "nmgmed")
        .must_equal("# Deletion to semanage file context path substitutions\n-defaub = nmgmed\n")
    end

    it "spells the fcontext branches as the module does" do
      Krikri::PluginHelpers::SefcontextCommands.add_fcontext_diff("/srv/x(/.*)?", "d", "system_u", "httpd_t", "s0")
        .must_equal("# Addition to semanage file context mappings\n+/srv/x(/.*)?      d      system_u:object_r:httpd_t:s0\n")
      Krikri::PluginHelpers::SefcontextCommands.change_fcontext_diff("/srv/x(/.*)?", "a",
        "system_u", "object_r", "old_t", "s0", "user_u", "httpd_t", "s0")
        .must_equal("# Change to semanage file context mappings\n" \
                    "-/srv/x(/.*)?      a      system_u:object_r:old_t:s0\n" \
                    "+/srv/x(/.*)?      a      user_u:object_r:httpd_t:s0\n")
      Krikri::PluginHelpers::SefcontextCommands.delete_fcontext_diff("/srv/x(/.*)?", "a",
        "system_u", "object_r", "old_t", "s0")
        .must_equal("# Deletion to semanage file context mappings\n-/srv/x(/.*)?      a      system_u:object_r:old_t:s0\n")
    end

    it "renders missing context fields as Python's None" do
      # A "<<none>>" record stores no user/role/range, so the module
      # formats those None fields literally as "None".
      Krikri::PluginHelpers::SefcontextCommands.delete_fcontext_diff("/srv/x", "a", nil, nil, "<<none>>", nil)
        .must_equal("# Deletion to semanage file context mappings\n-/srv/x      a      None:None:<<none>>:None\n")
    end
  end
end
