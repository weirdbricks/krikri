describe "divergence corpus" do
  it "replays 2589-flatpak-remote-run-command-shapes" do
    expected, actual, report = divergence_transcripts(2589, "flatpak-remote-run-command-shapes")
    assert_equal(expected, actual, report)
  end
end
