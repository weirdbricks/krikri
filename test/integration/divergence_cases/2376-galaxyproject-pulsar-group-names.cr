describe "divergence corpus" do
  it "replays 2376-galaxyproject-pulsar-group-names" do
    expected, actual, report = divergence_transcripts(2376, "galaxyproject-pulsar-group-names")
    assert_equal(expected, actual, report)
  end
end
