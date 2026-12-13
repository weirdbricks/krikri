describe "divergence corpus" do
  it "replays 2194-pip-requirements-freeze-probe" do
    expected, actual, report = divergence_transcripts(2194, "pip-requirements-freeze-probe")
    assert_equal(expected, actual, report)
  end
end
