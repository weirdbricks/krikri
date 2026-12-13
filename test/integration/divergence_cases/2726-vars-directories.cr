describe "divergence corpus" do
  it "replays 2726-vars-directories" do
    expected, actual, report = divergence_transcripts(2726, "vars-directories")
    assert_equal(expected, actual, report)
  end
end
