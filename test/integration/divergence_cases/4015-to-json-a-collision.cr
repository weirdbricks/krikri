describe "divergence corpus" do
  it "replays 4015-to-json-a-collision" do
    expected, actual, report = divergence_transcripts(4015, "to-json-a-collision")
    assert_equal(expected, actual, report)
  end
end
