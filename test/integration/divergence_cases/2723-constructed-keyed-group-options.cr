describe "divergence corpus" do
  it "replays 2723-constructed-keyed-group-options" do
    expected, actual, report = divergence_transcripts(2723, "constructed-keyed-group-options")
    assert_equal(expected, actual, report)
  end
end
