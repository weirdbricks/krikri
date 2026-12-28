describe "divergence corpus" do
  it "replays 3604-lazy-container-reads" do
    expected, actual, report = divergence_transcripts(3604, "lazy-container-reads")
    assert_equal(expected, actual, report)
  end
end
