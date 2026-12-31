require "../minitest_helper"
require "../../src/krikri/remote_staging"

# Issue #3795: the plugin-upload path's tmpdir probe must run (and report)
# the exact command ansible-core 2.21.6's ActionBase._make_tmp_path runs
# over the connection, so the failure message's "Failed command was:" text
# is a command the target genuinely executed. The expected strings below are
# the sh shell plugin's mkdtemp/expand_user/pwd output captured from the
# installed ansible-core (the corpus case 3795-staging-failure-not-ssh
# replays the whole failure transcript against real ansible's).
private TMP_NAME = "ansible-tmp-1798740277.351848-2326837-96596582843813"

describe "RemoteStaging.make_tmp_path_command" do
  it "reproduces ansible's sh-plugin mkdtemp command byte for byte" do
    Krikri::RemoteStaging.make_tmp_path_command("~k3795/.ansible/tmp", TMP_NAME).must_equal(
      %q[( umask 77 && mkdir -p "` echo ~k3795/.ansible/tmp `"&& mkdir "` echo ~k3795/.ansible/tmp/ansible-tmp-1798740277.351848-2326837-96596582843813 `" && echo ansible-tmp-1798740277.351848-2326837-96596582843813="` echo ~k3795/.ansible/tmp/ansible-tmp-1798740277.351848-2326837-96596582843813 `" )]
    )
  end

  it "names the generated directory under the resolved base, never a tilde of its own" do
    command = Krikri::RemoteStaging.make_tmp_path_command("/home/u/.ansible/tmp", TMP_NAME)
    command.must_include("/home/u/.ansible/tmp/#{TMP_NAME}")
    command.wont_include("~/")
  end
end

describe "RemoteStaging.expand_user_command" do
  it "echoes a safe ~user token unquoted, like ShellBase.expand_user" do
    Krikri::RemoteStaging.expand_user_command("~k3795").must_equal("echo ~k3795")
    Krikri::RemoteStaging.expand_user_command("~ok-user_1.2").must_equal("echo ~ok-user_1.2")
  end

  it "leaves a bare ~ unquoted (the check ShellBase.expand_user skips for it)" do
    Krikri::RemoteStaging.expand_user_command("~").must_equal("echo ~")
  end

  it "single-quotes a token outside _USER_HOME_PATH_RE" do
    Krikri::RemoteStaging.expand_user_command("~we ird").must_equal("echo '~we ird'")
    Krikri::RemoteStaging.expand_user_command("~bad$user").must_equal("echo '~bad$user'")
  end
end

describe "RemoteStaging.pwd_command" do
  it "is the sh plugin's backtick-quoted pwd echo" do
    Krikri::RemoteStaging.pwd_command.must_equal(%q[echo "`pwd`"])
  end
end

describe "RemoteStaging.tmpdir_sweep_command" do
  it "sweeps an unexpanded ~user path unquoted so the target expands it" do
    Krikri::RemoteStaging.tmpdir_sweep_command("~k3795/.ansible/tmp/#{TMP_NAME}")
      .must_equal("rm -f -r ~k3795/.ansible/tmp/#{TMP_NAME} > /dev/null 2>&1")
  end

  it "quotes a resolved home containing whitespace instead of word-splitting it" do
    Krikri::RemoteStaging.tmpdir_sweep_command("/home/my user/.ansible/tmp/#{TMP_NAME}")
      .must_equal("rm -f -r '/home/my user/.ansible/tmp/#{TMP_NAME}' > /dev/null 2>&1")
  end
end
