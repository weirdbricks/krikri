describe "divergence corpus" do
  it "replays 3552-pip-empty-executable" do
    expected, actual, report = divergence_transcripts(3552, "pip-empty-executable")
    assert_equal(expected, actual, report)
  end
end
