describe "divergence corpus" do
  it "replays 2165-ontic-awscli-aws-cli-configure-user-directories" do
    expected, actual, report = divergence_transcripts(2165, "ontic-awscli-aws-cli-configure-user-directories")
    assert_equal(expected, actual, report)
  end
end
