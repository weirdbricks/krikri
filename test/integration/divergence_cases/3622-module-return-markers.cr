describe "divergence corpus" do
  it "replays 3622-module-return-markers" do
    expected, actual, report = divergence_transcripts(3622, "module-return-markers")
    assert_equal(expected, actual, report)
  end
end
