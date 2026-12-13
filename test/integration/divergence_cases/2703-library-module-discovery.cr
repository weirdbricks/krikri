describe "divergence corpus" do
  it "replays 2703-library-module-discovery" do
    expected, actual, report = divergence_transcripts(2703, "library-module-discovery")
    assert_equal(expected, actual, report)
  end
end
