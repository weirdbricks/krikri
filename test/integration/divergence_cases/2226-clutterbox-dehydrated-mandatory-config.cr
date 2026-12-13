describe "divergence corpus" do
  it "replays 2226-clutterbox-dehydrated-mandatory-config" do
    expected, actual, report = divergence_transcripts(2226, "clutterbox-dehydrated-mandatory-config")
    assert_equal(expected, actual, report)
  end
end
