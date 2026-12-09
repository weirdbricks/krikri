describe "divergence corpus" do
  it "replays 2487-michaelsjp-hc-utils-default-boolean-arg" do
    expected, actual, report = divergence_transcripts(2487, "michaelsjp-hc-utils-default-boolean-arg")
    assert_equal(expected, actual, report)
  end
end
