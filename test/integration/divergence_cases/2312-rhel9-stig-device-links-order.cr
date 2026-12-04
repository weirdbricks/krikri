describe "divergence corpus" do
  it "replays 2312-rhel9-stig-device-links-order" do
    expected, actual, report = divergence_transcripts(2312, "rhel9-stig-device-links-order")
    assert_equal(expected, actual, report)
  end
end
