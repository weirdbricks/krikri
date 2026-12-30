describe "divergence corpus" do
  it "replays 3770-root-overflow-zero-base" do
    expected, actual, report = divergence_transcripts(3770, "root-overflow-zero-base")
    assert_equal(expected, actual, report)
  end
end
