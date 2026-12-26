describe "divergence corpus" do
  it "replays 3587-omit-keyword-fallback" do
    expected, actual, report = divergence_transcripts(3587, "omit-keyword-fallback")
    assert_equal(expected, actual, report)
  end
end
