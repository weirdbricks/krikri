describe "divergence corpus" do
  it "replays 2282-accelize-linux-kernel-deb-kernel-omit-arg" do
    expected, actual, report = divergence_transcripts(2282, "accelize-linux-kernel-deb-kernel-omit-arg")
    assert_equal(expected, actual, report)
  end
end
