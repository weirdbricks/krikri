describe "divergence corpus" do
  it "replays 3111-from-json-nonfinite" do
    expected, actual, report = divergence_transcripts(3111, "from-json-nonfinite")
    assert_equal(expected, actual, report)
  end
end
