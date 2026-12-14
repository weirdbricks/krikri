describe "divergence corpus" do
  it "replays 2822-constructed-custom-vars-plugins" do
    expected, actual, report = divergence_transcripts(2822, "constructed-custom-vars-plugins")
    assert_equal(expected, actual, report)
  end
end
