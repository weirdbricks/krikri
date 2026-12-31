describe "divergence corpus" do
  it "replays 3779-from-json-float-overflow" do
    expected, actual, report = divergence_transcripts(3779, "from-json-float-overflow")
    assert_equal(expected, actual, report)
  end
end
