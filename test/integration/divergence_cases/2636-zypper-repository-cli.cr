describe "divergence corpus" do
  it "replays 2636-zypper-repository-cli" do
    expected, actual, report = divergence_transcripts(2636, "zypper-repository-cli")
    assert_equal(expected, actual, report)
  end
end
