describe "divergence corpus" do
  it "replays 3140-filesystem-full-audit" do
    expected, actual, report = divergence_transcripts(3140, "filesystem-full-audit")
    assert_equal(expected, actual, report)
  end
end
