describe "divergence corpus" do
  it "replays 2811-constructed-use-vars-plugins" do
    expected, actual, report = divergence_transcripts(2811, "constructed-use-vars-plugins")
    assert_equal(expected, actual, report)
  end
end
