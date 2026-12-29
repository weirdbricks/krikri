describe "divergence corpus" do
  it "replays 3616-vars-dict-lazy-members" do
    expected, actual, report = divergence_transcripts(3616, "vars-dict-lazy-members")
    assert_equal(expected, actual, report)
  end
end
