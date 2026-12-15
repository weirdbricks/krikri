describe "divergence corpus" do
  it "replays 2884-with-together-mapping-term" do
    expected, actual, report = divergence_transcripts(2884, "with-together-mapping-term")
    assert_equal(expected, actual, report)
  end
end
