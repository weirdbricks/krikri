describe "divergence corpus" do
  it "replays 2246-influxdb-subdir-fqcr-unresolvable" do
    expected, actual, report = divergence_transcripts(2246, "influxdb-subdir-fqcr-unresolvable")
    assert_equal(expected, actual, report)
  end
end
