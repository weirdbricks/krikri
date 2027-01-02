describe "divergence corpus" do
  it "replays 3963-deb822-unwritable-sources-dir" do
    expected, actual, report = divergence_transcripts(3963, "deb822-unwritable-sources-dir")
    assert_equal(expected, actual, report)
  end
end
