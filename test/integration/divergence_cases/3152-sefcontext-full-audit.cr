describe "divergence corpus" do
  it "replays 3152-sefcontext-full-audit" do
    expected, actual, report = divergence_transcripts(3152, "sefcontext-full-audit")
    assert_equal(expected, actual, report)
  end
end
