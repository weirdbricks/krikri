describe "divergence corpus 3856 ssh unknown error" do
  it "replays 3856-remote-tmp-ssh-unknown-error" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3856, "remote-tmp-ssh-unknown-error")
    assert_equal(expected, actual, report)
    # The UNREACHABLE booking exits 4 (the captured exit_code.txt pins it);
    # the transcript alone would not catch a booking that exits 0.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
