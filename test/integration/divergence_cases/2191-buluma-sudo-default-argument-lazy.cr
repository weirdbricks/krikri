describe "divergence corpus" do
  it "replays 2191-buluma-sudo-default-argument-lazy" do
    expected, actual, report = divergence_transcripts(2191, "buluma-sudo-default-argument-lazy")
    assert_equal(expected, actual, report)
  end
end
