describe "divergence corpus" do
  it "replays 2295-derjd-icinga2downtime-skipped-block-register" do
    expected, actual, report = divergence_transcripts(2295, "derjd-icinga2downtime-skipped-block-register")
    assert_equal(expected, actual, report)
  end
end
