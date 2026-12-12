describe "divergence corpus" do
  it "replays 2551-gather-facts-rejected-argument" do
    expected, actual, report = divergence_transcripts(2551, "gather-facts-rejected-argument")
    assert_equal(expected, actual, report)
  end
end
