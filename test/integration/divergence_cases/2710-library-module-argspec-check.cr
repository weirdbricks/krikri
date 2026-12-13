describe "divergence corpus" do
  it "replays 2710-library-module-argspec-check" do
    expected, actual, report = divergence_transcripts(2710, "library-module-argspec-check")
    assert_equal(expected, actual, report)
  end
end
