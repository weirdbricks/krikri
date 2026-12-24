describe "divergence corpus" do
  it "replays 3506-conditional-group-names" do
    expected, actual, report = divergence_transcripts(3506, "conditional-group-names")
    assert_equal(expected, actual, report)
  end
end
