describe "divergence corpus" do
  it "replays 2710-library-module-argspec" do
    expected, actual, report = divergence_transcripts(2710, "library-module-argspec")
    assert_equal(expected, actual, report)
  end
end
