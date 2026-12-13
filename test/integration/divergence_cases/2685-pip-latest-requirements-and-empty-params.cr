describe "divergence corpus" do
  it "replays 2685-pip-latest-requirements-and-empty-params" do
    expected, actual, report = divergence_transcripts(2685, "pip-latest-requirements-and-empty-params")
    assert_equal(expected, actual, report)
  end
end
