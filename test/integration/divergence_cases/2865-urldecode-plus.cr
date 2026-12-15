describe "divergence corpus" do
  it "replays 2865-urldecode-plus" do
    expected, actual, report = divergence_transcripts(2865, "urldecode-plus")
    assert_equal(expected, actual, report)
  end
end
