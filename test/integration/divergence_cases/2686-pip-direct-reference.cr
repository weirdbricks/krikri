describe "divergence corpus" do
  it "replays 2686-pip-direct-reference" do
    expected, actual, report = divergence_transcripts(2686, "pip-direct-reference")
    assert_equal(expected, actual, report)
  end
end
