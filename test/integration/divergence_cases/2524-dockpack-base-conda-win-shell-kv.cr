describe "divergence corpus" do
  it "replays 2524-dockpack-base-conda-win-shell-kv" do
    expected, actual, report = divergence_transcripts(2524, "dockpack-base-conda-win-shell-kv")
    assert_equal(expected, actual, report)
  end
end
