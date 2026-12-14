describe "divergence corpus" do
  it "replays 2824-dict-key-marker-loop" do
    expected, actual, report = divergence_transcripts(2824, "dict-key-marker-loop")
    assert_equal(expected, actual, report)
  end
end
