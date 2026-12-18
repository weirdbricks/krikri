describe "divergence corpus" do
  it "replays 2988-jaredledvina-sensu-combine-origin" do
    expected, actual, report = divergence_transcripts(2988, "jaredledvina-sensu-combine-origin")
    assert_equal(expected, actual, report)
  end
end
