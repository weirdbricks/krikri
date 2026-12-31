describe "divergence corpus 3795" do
  it "replays 3795-staging-failure-not-ssh" do
    expected, actual, report = divergence_transcripts(3795, "staging-failure-not-ssh")
    assert_equal(expected, actual, report)
  end
end
