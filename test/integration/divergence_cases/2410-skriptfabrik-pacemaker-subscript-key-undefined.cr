describe "divergence corpus" do
  it "replays 2410-skriptfabrik-pacemaker-subscript-key-undefined" do
    expected, actual, report = divergence_transcripts(2410, "skriptfabrik-pacemaker-subscript-key-undefined")
    assert_equal(expected, actual, report)
  end
end
