describe "divergence corpus" do
  it "replays 2095-pip-missing-packaging" do
    expected, actual, report = divergence_transcripts(2095, "pip-missing-packaging")
    assert_equal(expected, actual, report)
  end
end
