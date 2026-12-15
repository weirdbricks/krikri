describe "divergence corpus" do
  it "replays 2890-lazy-var-python-types" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2890, "lazy-var-python-types")
    assert_equal(expected, actual, report)
    # The play ends on a filter failure, whose process status is part of the
    # behaviour (real exits 2 on the yaml dumper's refusal).
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
