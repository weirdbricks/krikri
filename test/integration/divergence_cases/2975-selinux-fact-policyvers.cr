describe "divergence corpus" do
  it "replays 2975-selinux-fact-policyvers" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2975, "selinux-fact-policyvers")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
