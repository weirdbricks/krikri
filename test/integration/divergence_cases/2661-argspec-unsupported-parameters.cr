describe "divergence corpus" do
  it "replays 2661-argspec-unsupported-parameters" do
    expected, actual, report = divergence_transcripts(2661, "argspec-unsupported-parameters")
    assert_equal(expected, actual, report)
  end
end
