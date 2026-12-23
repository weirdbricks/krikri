describe "divergence corpus" do
  it "replays 3223-mondoolabs-mondoo-undefined-is-not-guard" do
    expected, actual, report, expected_rc, actual_rc = divergence_transcripts_and_exit(3223, "mondoolabs-mondoo-undefined-is-not-guard")
    assert_equal(expected, actual, report)
    assert_equal(expected_rc, actual_rc) unless expected_rc.nil?
  end
end
