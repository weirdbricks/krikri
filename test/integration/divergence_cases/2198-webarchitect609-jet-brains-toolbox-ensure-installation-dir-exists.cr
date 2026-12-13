describe "divergence corpus" do
  it "replays 2198-webarchitect609-jet-brains-toolbox-ensure-installation-dir-exists" do
    expected, actual, report = divergence_transcripts(2198, "webarchitect609-jet-brains-toolbox-ensure-installation-dir-exists")
    assert_equal(expected, actual, report)
  end
end
