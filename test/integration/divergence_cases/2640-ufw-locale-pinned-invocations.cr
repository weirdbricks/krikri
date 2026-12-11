describe "divergence corpus" do
  it "replays 2640-ufw-locale-pinned-invocations" do
    expected, actual, report = divergence_transcripts(2640, "ufw-locale-pinned-invocations")
    assert_equal(expected, actual, report)
  end
end
