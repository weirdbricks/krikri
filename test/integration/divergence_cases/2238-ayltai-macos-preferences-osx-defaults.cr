describe "divergence corpus" do
  it "replays 2238-ayltai-macos-preferences-osx-defaults" do
    expected, actual, report = divergence_transcripts(2238, "ayltai-macos-preferences-osx-defaults")
    assert_equal(expected, actual, report)
  end
end
