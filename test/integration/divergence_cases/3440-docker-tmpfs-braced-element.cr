describe "divergence corpus" do
  it "replays 3440-docker-tmpfs-braced-element" do
    expected, actual, report = divergence_transcripts(3440, "docker-tmpfs-braced-element")
    assert_equal(expected, actual, report)
  end
end
