describe "divergence corpus" do
  it "replays 2443-p4t12ick-ludus-ar-windows-win-shell-pwsh" do
    expected, actual, report = divergence_transcripts(2443, "p4t12ick-ludus-ar-windows-win-shell-pwsh")
    assert_equal(expected, actual, report)
  end
end
