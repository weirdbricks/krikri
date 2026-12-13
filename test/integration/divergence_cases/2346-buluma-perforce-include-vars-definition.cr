describe "divergence corpus" do
  it "replays 2346-buluma-perforce-include-vars-definition" do
    expected, actual, report = divergence_transcripts(2346, "buluma-perforce-include-vars-definition")
    assert_equal(expected, actual, report)
  end
end
