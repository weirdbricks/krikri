describe "divergence corpus" do
  it "replays 2653-flatpak-argument-shapes" do
    expected, actual, report = divergence_transcripts(2653, "flatpak-argument-shapes")
    assert_equal(expected, actual, report)
  end
end
