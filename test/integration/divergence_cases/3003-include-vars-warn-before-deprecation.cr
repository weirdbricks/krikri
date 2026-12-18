describe "divergence corpus" do
  it "replays 3003-include-vars-warn-before-deprecation" do
    expected, actual, report = divergence_transcripts(3003, "include-vars-warn-before-deprecation")
    assert_equal(expected, actual, report)
  end
end
