describe "divergence corpus" do
  it "replays 2860-config-definition-set" do
    expected, actual, report = divergence_transcripts(2860, "config-definition-set")
    assert_equal(expected, actual, report)
  end
end
