describe "divergence corpus" do
  it "replays 2775-import-playbook-undefined-path" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(2775, "import-playbook-undefined-path")
    assert_equal(expected, actual, report)
    # A load refusal can differ in process status alone, which the transcript
    # does not carry; the captured exit_code.txt pins it.
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
