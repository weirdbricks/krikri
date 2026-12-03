describe "divergence corpus" do
  it "replays 2272-whole-span-surrounding-whitespace" do
    expected, actual, report = divergence_transcripts(2272, "whole-span-surrounding-whitespace")
    assert_equal(expected, actual, report)
  end
end
