describe "divergence corpus" do
  it "replays 2416-amtega-python-never-tag-dependency" do
    expected, actual, report = divergence_transcripts(2416, "amtega-python-never-tag-dependency")
    assert_equal(expected, actual, report)
  end
end
