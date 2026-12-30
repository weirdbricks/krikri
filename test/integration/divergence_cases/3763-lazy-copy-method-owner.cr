describe "divergence corpus" do
  it "replays 3763-lazy-copy-method-owner" do
    expected, actual, report = divergence_transcripts(3763, "lazy-copy-method-owner")
    assert_equal(expected, actual, report)
  end
end
