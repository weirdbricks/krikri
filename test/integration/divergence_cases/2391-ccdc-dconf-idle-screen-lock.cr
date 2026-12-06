describe "divergence corpus" do
  it "replays 2391-ccdc-dconf-idle-screen-lock" do
    expected, actual, report = divergence_transcripts(2391, "ccdc-dconf-idle-screen-lock")
    assert_equal(expected, actual, report)
  end
end
