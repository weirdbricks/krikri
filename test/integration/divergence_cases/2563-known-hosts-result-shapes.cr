describe "divergence corpus" do
  it "replays 2563-known-hosts-result-shapes" do
    expected, actual, report = divergence_transcripts(2563, "known-hosts-result-shapes")
    assert_equal(expected, actual, report)
  end
end
