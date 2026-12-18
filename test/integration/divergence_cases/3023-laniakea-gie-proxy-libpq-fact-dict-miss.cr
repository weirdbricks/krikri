describe "divergence corpus" do
  it "replays 3023-laniakea-gie-proxy-libpq-fact-dict-miss" do
    expected, actual, report = divergence_transcripts(3023, "laniakea-gie-proxy-libpq-fact-dict-miss")
    assert_equal(expected, actual, report)
  end
end
