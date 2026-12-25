describe "divergence corpus" do
  it "replays 3525-config-lookup-env-values" do
    expected, actual, report = divergence_transcripts(3525, "config-lookup-env-values")
    assert_equal(expected, actual, report)
  end
end
