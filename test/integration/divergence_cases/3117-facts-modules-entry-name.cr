describe "divergence corpus" do
  it "replays 3117-facts-modules-entry-name" do
    expected, actual, report = divergence_transcripts(3117, "facts-modules-entry-name")
    assert_equal(expected, actual, report)
  end
end
