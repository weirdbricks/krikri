describe "divergence corpus" do
  it "replays 3802-from-json-bare-minus" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3802, "from-json-bare-minus")
    assert_equal(expected, actual, report)
    # The task fails in both engines; the refusal must not differ in
    # process status alone, so the captured exit_code.txt is pinned too.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
