describe "divergence corpus" do
  it "replays 3830-subset-superset-missing-second-arg" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3830, "subset-superset-missing-second-arg")
    assert_equal(expected, actual, report)
    # A test-plugin refusal can differ in process status alone, which the
    # transcript does not carry; the captured exit_code.txt pins it.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
