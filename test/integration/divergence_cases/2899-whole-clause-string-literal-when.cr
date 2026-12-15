describe "divergence corpus" do
  it "replays 2899-whole-clause-string-literal-when" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2899, "whole-clause-string-literal-when")
    assert_equal(expected, actual, report)
    # The divergence is a run-vs-abort difference whose whole observable is
    # the failed transcript and the process status real exits with.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
