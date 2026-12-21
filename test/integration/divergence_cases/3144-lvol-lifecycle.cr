describe "divergence corpus" do
  it "replays 3144-lvol-lifecycle" do
    expected, actual, report = divergence_transcripts(3144, "lvol-lifecycle")
    assert_equal(expected, actual, report)
  end
end
