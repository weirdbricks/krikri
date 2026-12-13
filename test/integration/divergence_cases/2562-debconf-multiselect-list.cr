describe "divergence corpus" do
  it "replays 2562-debconf-multiselect-list" do
    expected, actual, report = divergence_transcripts(2562, "debconf-multiselect-list")
    assert_equal(expected, actual, report)
  end
end
