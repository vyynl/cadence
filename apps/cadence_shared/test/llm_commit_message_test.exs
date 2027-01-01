defmodule Cadence.Shared.LLM.CommitMessageTest do
  use ExUnit.Case, async: true

  alias Cadence.Shared.LLM.CommitMessage

  describe "parse/1" do
    test "parses a well-formed response" do
      text = "SUMMARY: Add feature\nFLAG: in-progress\nDETAIL:\n- first thing\n- second thing\n"

      assert {:ok,
              %{
                summary: "Add feature",
                flag: :"in-progress",
                details: ["first thing", "second thing"]
              }} =
               CommitMessage.parse(text)
    end

    test "parses a response with no details" do
      assert {:ok, %{summary: "Just a summary", flag: :broken, details: []}} =
               CommitMessage.parse("SUMMARY: Just a summary\nFLAG: broken\n")
    end

    test "returns error when the summary is missing" do
      assert {:error, :missing_summary} = CommitMessage.parse("FLAG: broken\n")
      assert {:error, :missing_summary} = CommitMessage.parse("")
    end

    test "returns a nil flag for an unrecognized flag" do
      assert {:ok, %{flag: nil}} = CommitMessage.parse("SUMMARY: x\nFLAG: nonsense\n")
    end

    test "tolerates CRLF and blank lines" do
      text = "SUMMARY: Win\r\n\r\nFLAG: broken\r\nDETAIL:\r\n- a\r\n"
      assert {:ok, %{summary: "Win", flag: :broken, details: ["a"]}} = CommitMessage.parse(text)
    end
  end

  describe "clamp_flag/1" do
    test "never promotes to functioning" do
      assert CommitMessage.clamp_flag(:functioning) == :"in-progress"
    end

    test "passes through in-progress and broken" do
      assert CommitMessage.clamp_flag(:"in-progress") == :"in-progress"
      assert CommitMessage.clamp_flag(:broken) == :broken
    end

    test "defaults unknown or nil to in-progress" do
      assert CommitMessage.clamp_flag(nil) == :"in-progress"
      assert CommitMessage.clamp_flag(:weird) == :"in-progress"
    end
  end

  describe "render/1" do
    test "renders the summary alone when there are no details" do
      assert CommitMessage.render(%{summary: "s", details: []}) == "s"
    end

    test "renders the summary plus bullets" do
      assert CommitMessage.render(%{summary: "s", details: ["a", "b"]}) == "s\n\n- a\n- b"
    end
  end

  describe "build_prompt/1" do
    test "injects the diff into the template" do
      prompt = CommitMessage.build_prompt("DIFFTEXT")

      assert prompt =~ "DIFFTEXT"
      refute prompt =~ "{{diff}}"
      assert prompt =~ "SUMMARY:"
    end
  end

  describe "diff_to_text/2" do
    test "renders added, modified, and deleted paths with new contents" do
      changes = [
        %{path: "a.ex", status: :added, old_content: nil, new_content: "new"},
        %{path: "b.ex", status: :modified, old_content: "old", new_content: "newb"},
        %{path: "c.ex", status: :deleted, old_content: "gone", new_content: nil}
      ]

      text = CommitMessage.diff_to_text(changes)

      assert text =~ "A a.ex\nnew"
      assert text =~ "M b.ex\nnewb"
      assert text =~ "D c.ex"
      refute text =~ "gone"
    end

    test "truncates oversized contents to the total byte budget" do
      changes = [
        %{
          path: "a.ex",
          status: :added,
          old_content: nil,
          new_content: String.duplicate("abcdefgh", 10)
        }
      ]

      text = CommitMessage.diff_to_text(changes, 500)

      assert text =~ "A a.ex\n"
      assert text =~ "abcdefgh"
      refute text =~ "truncated"

      capped = CommitMessage.diff_to_text(changes, 40)
      assert byte_size(capped) <= 40
      assert capped =~ "truncated"
      assert String.valid?(capped)
    end

    test "caps the total multi-file diff across many files" do
      changes =
        for index <- 1..20 do
          %{
            path: "file#{index}.txt",
            status: :added,
            old_content: nil,
            new_content: String.duplicate("x", 1_000)
          }
        end

      text = CommitMessage.diff_to_text(changes, 512)

      assert byte_size(text) <= 512
      assert text =~ "truncated"
      assert String.valid?(text)
    end

    test "marks binary paths and keeps the prompt JSON-encodable" do
      changes = [
        %{path: <<0xFF, 0xFE>>, status: :added, old_content: nil, new_content: "x"}
      ]

      text = CommitMessage.diff_to_text(changes)

      assert text =~ "(binary path, 2 bytes)"
      assert String.valid?(text)
      assert is_binary(Jason.encode!(CommitMessage.build_prompt(text)))
    end

    test "marks binary files instead of inlining non-UTF-8 bytes" do
      png = <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0>>

      changes = [
        %{path: "a.ex", status: :added, old_content: nil, new_content: "new"},
        %{path: "logo.png", status: :modified, old_content: png, new_content: png}
      ]

      text = CommitMessage.diff_to_text(changes)

      assert text =~ "M logo.png\n(binary file, 9 bytes)"
      refute text =~ <<0x89>>
      assert String.valid?(text)
      assert is_binary(Jason.encode!(CommitMessage.build_prompt(text)))
    end

    test "truncation keeps multibyte UTF-8 valid" do
      content = String.duplicate("é", 100)
      changes = [%{path: "a.txt", status: :added, old_content: nil, new_content: content}]

      text = CommitMessage.diff_to_text(changes, 32)

      assert String.valid?(text)
      assert byte_size(text) <= 32
      assert text =~ "truncated"
      assert String.ends_with?(text, "(truncated)")
    end
  end
end
