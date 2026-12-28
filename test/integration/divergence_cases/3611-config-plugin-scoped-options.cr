describe "divergence corpus" do
  it "replays 3611-config-plugin-scoped-options" do
    expected, actual, report = divergence_transcripts(3611, "config-plugin-scoped-options")
    assert_equal(expected, actual, report)
  end
end
