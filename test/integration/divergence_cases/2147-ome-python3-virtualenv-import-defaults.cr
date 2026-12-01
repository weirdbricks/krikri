describe "divergence corpus" do
  it "replays 2147-ome-python3-virtualenv-import-defaults" do
    expected, actual, report = divergence_transcripts(2147, "ome-python3-virtualenv-import-defaults")
    assert_equal(expected, actual, report)
  end
end
