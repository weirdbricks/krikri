describe "divergence corpus" do
  it "replays 1993-free-form-name-param-deprecation-origin" do
    expected, actual, report = divergence_transcripts(1993, "free-form-name-param-deprecation-origin")
    assert_equal(expected, actual, report)
  end
end
