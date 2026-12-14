describe "divergence corpus" do
  it "replays 2755-config-unknown-option" do
    expected, actual, report = divergence_transcripts(2755, "config-unknown-option")
    assert_equal(expected, actual, report)
  end
end
