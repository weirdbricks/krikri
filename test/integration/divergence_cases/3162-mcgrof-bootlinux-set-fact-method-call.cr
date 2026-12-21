describe "divergence corpus" do
  it "replays 3162-mcgrof-bootlinux-set-fact-method-call" do
    expected, actual, report = divergence_transcripts(3162, "mcgrof-bootlinux-set-fact-method-call")
    assert_equal(expected, actual, report)
  end
end
