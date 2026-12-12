describe "divergence corpus" do
  it "replays 2577-firewalld-offline-validation" do
    expected, actual, report = divergence_transcripts(2577, "firewalld-offline-validation")
    assert_equal(expected, actual, report)
  end
end
