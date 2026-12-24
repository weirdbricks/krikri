describe "divergence corpus" do
  it "replays 3476-name-error-shapes" do
    expected, actual, report = divergence_transcripts(3476, "name-error-shapes")
    assert_equal(expected, actual, report)
  end
end
