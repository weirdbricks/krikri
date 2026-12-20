describe "divergence corpus" do
  it "replays 3117-facts-modules-merge-warnings" do
    expected, actual, report = divergence_transcripts(3117, "facts-modules-merge-warnings")
    assert_equal(expected, actual, report)
  end
end
