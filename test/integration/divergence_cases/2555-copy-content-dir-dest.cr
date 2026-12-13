describe "divergence corpus" do
  it "replays 2555-copy-content-dir-dest" do
    expected, actual, report = divergence_transcripts(2555, "copy-content-dir-dest")
    assert_equal(expected, actual, report)
  end
end
