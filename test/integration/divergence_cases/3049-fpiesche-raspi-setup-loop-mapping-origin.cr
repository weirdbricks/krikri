describe "divergence corpus" do
  it "replays 3049-fpiesche-raspi-setup-loop-mapping-origin" do
    expected, actual, report = divergence_transcripts(3049, "fpiesche-raspi-setup-loop-mapping-origin")
    assert_equal(expected, actual, report)
  end
end
