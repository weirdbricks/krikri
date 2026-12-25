describe "divergence corpus" do
  it "replays 3307-bigint-python-type-name" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3307, "bigint-python-type-name")
    assert_equal(expected, actual, report)
    # The failing task's nonzero exit status is part of the case's behaviour.
    assert_equal(expected_rc, actual_rc)
  end
end
