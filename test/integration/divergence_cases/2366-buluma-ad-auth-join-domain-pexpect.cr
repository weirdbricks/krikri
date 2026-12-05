describe "divergence corpus" do
  it "replays 2366-buluma-ad-auth-join-domain-pexpect" do
    expected, actual, report = divergence_transcripts(2366, "buluma-ad-auth-join-domain-pexpect")
    assert_equal(expected, actual, report)
  end
end
