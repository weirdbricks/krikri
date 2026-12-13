describe "divergence corpus" do
  it "replays 2596-include-vars-precedence" do
    expected, actual, report = divergence_transcripts(2596, "include-vars-precedence")
    assert_equal(expected, actual, report)
  end
end
