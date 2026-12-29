describe "divergence corpus" do
  it "replays 3616-constructed-bool-options" do
    expected, actual, report = divergence_transcripts(3616, "constructed-bool-options")
    assert_equal(expected, actual, report)
  end
end
