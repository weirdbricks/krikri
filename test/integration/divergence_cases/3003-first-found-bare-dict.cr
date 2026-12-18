describe "divergence corpus" do
  it "replays 3003-first-found-bare-dict" do
    expected, actual, report = divergence_transcripts(3003, "first-found-bare-dict")
    assert_equal(expected, actual, report)
  end
end
