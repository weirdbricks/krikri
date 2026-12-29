describe "divergence corpus" do
  it "replays 3619-add-host-groups-templated-origin" do
    expected, actual, report = divergence_transcripts(3619, "add-host-groups-templated-origin")
    assert_equal(expected, actual, report)
  end
end
