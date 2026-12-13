describe "divergence corpus" do
  it "replays 2323-rhel9-stig-prelim-device-links-order" do
    expected, actual, report = divergence_transcripts(2323, "rhel9-stig-prelim-device-links-order")
    assert_equal(expected, actual, report)
  end
end
