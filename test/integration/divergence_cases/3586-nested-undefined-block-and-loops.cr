describe "divergence corpus" do
  it "replays 3586-nested-undefined-block-and-loops" do
    expected, actual, report = divergence_transcripts(3586, "nested-undefined-block-and-loops")
    assert_equal(expected, actual, report)
  end
end
