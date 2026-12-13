describe "divergence corpus" do
  it "replays 2250-lfit-system-update-update-all-packages" do
    expected, actual, report = divergence_transcripts(2250, "lfit-system-update-update-all-packages")
    assert_equal(expected, actual, report)
  end
end
