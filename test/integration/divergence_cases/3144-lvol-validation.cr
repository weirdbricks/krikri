describe "divergence corpus" do
  it "replays 3144-lvol-validation" do
    expected, actual, report = divergence_transcripts(3144, "lvol-validation")
    assert_equal(expected, actual, report)
  end
end
