describe "divergence corpus" do
  it "replays 2596-include-register-shape" do
    expected, actual, report = divergence_transcripts(2596, "include-register-shape")
    assert_equal(expected, actual, report)
  end
end
