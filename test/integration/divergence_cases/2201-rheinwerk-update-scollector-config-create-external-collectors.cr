describe "divergence corpus" do
  it "replays 2201-rheinwerk-update-scollector-config-create-external-collectors" do
    expected, actual, report = divergence_transcripts(2201, "rheinwerk-update-scollector-config-create-external-collectors")
    assert_equal(expected, actual, report)
  end
end
