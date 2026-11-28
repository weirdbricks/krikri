describe "divergence corpus" do
  it "replays 1989-pierky-arouteserver-when-item-undefined" do
    expected, actual, report = divergence_transcripts(1989, "pierky-arouteserver-when-item-undefined")
    assert_equal(expected, actual, report)
  end
end
