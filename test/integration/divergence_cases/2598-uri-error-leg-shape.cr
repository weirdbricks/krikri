describe "divergence corpus" do
  it "replays 2598-uri-error-leg-shape" do
    expected, actual, report = divergence_transcripts(2598, "uri-error-leg-shape")
    assert_equal(expected, actual, report)
  end
end
