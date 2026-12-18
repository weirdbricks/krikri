describe "divergence corpus" do
  it "replays 3030-atom-unparseable-local-rpm" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3030, "atom-unparseable-local-rpm")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
