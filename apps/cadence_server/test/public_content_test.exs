defmodule Cadence.Server.PublicContentTest do
  use ExUnit.Case, async: true

  alias Cadence.Server.PublicContent

  @github_token "ghp_" <> "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8"
  @aws_key "AKIA" <> "Z3XQ7K9M2P4R8T6V"
  @anthropic_key "sk-ant-api03-" <> "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8"
  @password "V6yH2kP9" <> "mQ4xR7tB"
  @demo_password "myDemoPassw0rd" <> "X9"
  @all_letters "correcthorsebatterystaple"
  @punct_secret "P@ssw0rd!AbCdEf12"
  @product_secret "prod-test-AbCd1234567890"
  @base64_secret "AbCd1234+/EfGhIj=="
  @openai_project_key "sk-proj-" <> "A1b2C3d4E5f6G7h8I9j0K1l2M3n4"
  @passphrase "my dog ate 7 tacos"
  @demo_prefixed_token "ghp_demo" <> "A1b2C3d4E5f6G7h8I9j0K1l2"
  @client_secret_like "client-secret-2026"
  @test_secret_like "test-password-2026"

  @private_key_body "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAABlwAAAAdzc2gtcnNh\n" <>
                      "AAAA8T2fQ9mZ4kL7vN1xR6pW3sY8hJ0cD5bG2uK9oP4qM7rT1vX6yB3nF8wC0dE5gH2jL9"

  describe "redact/1" do
    test "leaves ordinary commit messages unchanged" do
      assert PublicContent.redact("fix token parsing in the auth flow") ==
               {"fix token parsing in the auth flow", []}
    end

    test "redacts provider tokens and reports findings" do
      text = "export GITHUB_TOKEN=#{@github_token}"

      assert {redacted, findings} = PublicContent.redact(text)
      assert redacted =~ "[REDACTED]"
      refute redacted =~ "ghp_"
      assert :github_token in findings
    end

    test "redacts AWS access key IDs" do
      {redacted, findings} = PublicContent.redact("key #{@aws_key}")

      assert redacted =~ "[REDACTED]"
      assert :aws_access_key in findings
    end

    test "redacts private key blocks" do
      text = """
      before
      -----BEGIN OPENSSH PRIVATE KEY-----
      #{@private_key_body}
      -----END OPENSSH PRIVATE KEY-----
      after
      """

      {redacted, findings} = PublicContent.redact(text)

      assert redacted =~ "[REDACTED]"
      refute redacted =~ @private_key_body
      assert :private_key in findings
    end

    test "redacts generic assignments" do
      for text <- [
            assignment("password", ~s("#{@password}")),
            assignment("password", ~s("#{@demo_password}")),
            assignment("password", ~s("#{@all_letters}")),
            assignment("password", ~s("#{@punct_secret}")),
            assignment("api_key", ~s("#{@product_secret}")),
            assignment("password", @base64_secret, "="),
            assignment(~s("password"), ~s("#{@punct_secret}"), ": ")
          ] do
        assert {redacted, findings} = PublicContent.redact(text)
        assert redacted =~ "[REDACTED]"
        assert :generic_assignment in findings
      end
    end

    test "ignores obvious placeholder fixture tokens" do
      for text <- [
            "export GITHUB_TOKEN=ghp_abcdefghijklmnopqrstuvwxyz0123456789",
            "GITHUB_TOKEN=ghp_demo000000000000000000000000000000",
            "key AKIAIOSFODNN7EXAMPLE",
            ~s(password = "correct-horse-battery"),
            ~s(password: "valid_password_123"),
            ~s(password: "password123456"),
            ~s(password = "correct horse battery staple"),
            ~s|ADMIN_PASSWORD="$(openssl rand -hex 16)"|,
            "-----BEGIN OPENSSH PRIVATE KEY-----\nc2VjcmV0\n-----END OPENSSH PRIVATE KEY-----"
          ] do
        assert {redacted, findings} = PublicContent.redact(text)
        assert redacted == text
        assert findings == []
      end
    end

    test "redacts underscore-prefixed env keys, passphrases, and sk-proj keys" do
      cases = [
        {assignment("OPENAI_API_KEY", @openai_project_key), :openai_key},
        {assignment("DATABASE_PASSWORD", ~s("#{@punct_secret}")), :generic_assignment},
        {assignment("AWS_SECRET_ACCESS_KEY", ~s("#{@base64_secret}")), :generic_assignment},
        {assignment("GITHUB_TOKEN", @github_token), :github_token},
        {assignment("password", ~s("#{@passphrase}")), :generic_assignment},
        {assignment("password", ~s("#{@client_secret_like}")), :generic_assignment},
        {assignment("password", ~s("#{@test_secret_like}")), :generic_assignment}
      ]

      for {text, expected} <- cases do
        assert {redacted, findings} = PublicContent.redact(text)
        assert redacted =~ "[REDACTED]"
        assert expected in findings
      end
    end

    test "does not suppress real-looking tokens that merely contain fixture words" do
      for token <- [
            "ghp_" <> "A1b2demoC3d4E5f6G7h8I9j0K1l2M3n4",
            @demo_prefixed_token
          ] do
        assert {redacted, findings} = PublicContent.redact("token: #{token}")
        assert redacted =~ "[REDACTED]"
        refute redacted =~ token
        assert :github_token in findings
      end
    end

    test "ignores code references that look like generic assignments" do
      for text <- [
            ~s|client_secret: System.get_env("CAD_OAUTH_CLIENT_SECRET")|,
            ~s|api_key: System.get_env("CAD_LLM_API_KEY")|,
            "secret: TOTP.format_secret(secret)",
            "token: proposal.token",
            "password: fetch_secret_value()"
          ] do
        assert PublicContent.redact(text) == {text, []}
      end
    end
  end

  describe "redact_message/1" do
    test "returns nil for nil" do
      assert PublicContent.redact_message(nil) == nil
    end

    test "returns the redacted string" do
      assert PublicContent.redact_message("token: #{@github_token}") ==
               "token: [REDACTED]"
    end
  end

  describe "matches/1" do
    test "returns non-placeholder byte offsets for highlighted evidence" do
      text = "x #{@aws_key} y"

      assert [%{pattern: :aws_access_key, start: 2, length: length}] =
               PublicContent.matches(text)

      assert binary_part(text, 2, length) == @aws_key
      assert PublicContent.matches("key AKIAIOSFODNN7EXAMPLE") == []
    end

    test "returns generic-assignment offsets and ignores invalid UTF-8" do
      text = "prefix\nAPI_KEY=AbCd1234+/EfGhIj==\nsuffix\n"
      matches = PublicContent.matches(text)

      assert Enum.any?(matches, fn %{pattern: :generic_assignment, start: start, length: length} ->
               start >= 0 and start + length <= byte_size(text) and
                 String.valid?(binary_part(text, start, length))
             end)

      assert PublicContent.matches(<<0xFF, 0xFE>> <> " token: " <> @github_token) == []
    end
  end

  describe "sensitive?/1" do
    test "detects a secret" do
      assert PublicContent.sensitive?(@anthropic_key)
    end

    test "does not flag an ordinary message" do
      refute PublicContent.sensitive?("update README")
    end
  end

  describe "path filtering" do
    test "flags sensitive basenames" do
      for path <- [
            ".env",
            ".env.local",
            "llm.env",
            "config/secrets.env",
            "prod.env.local",
            "app.env.bak",
            "secrets.env.local",
            "config/prod.pem",
            "id_rsa",
            "secrets.yml"
          ] do
        assert PublicContent.sensitive_path?(path), "expected #{path} to be sensitive"
      end
    end

    test "does not treat source or documentation files named secrets/credentials as sensitive" do
      refute PublicContent.sensitive_path?("apps/cadence_server/lib/cadence/server/secrets.ex")
      refute PublicContent.sensitive_path?("lib/credentials.lua")
      refute PublicContent.sensitive_path?("docs/secrets.md")
      assert PublicContent.sensitive_path?("config/secrets.yml")
      assert PublicContent.sensitive_path?("config/credentials.json")
    end

    test "allows example/template names but still flags the path" do
      assert PublicContent.sensitive_path?(".env.example")
      assert PublicContent.allowed_sensitive_path?(".env.example")
      assert PublicContent.allowed_sensitive_path?("config/credentials.example")
      refute PublicContent.allowed_sensitive_path?(".env.local")
    end

    test "filters entries and counts hidden files" do
      entries = [
        %{path: "README.md", name: "README.md", type: :blob},
        %{path: ".env", name: ".env", type: :blob},
        %{path: ".env.example", name: ".env.example", type: :blob},
        %{path: "src", name: "src", type: :tree}
      ]

      assert {visible, 1} = PublicContent.filter_entries(entries)
      assert Enum.map(visible, & &1.path) == ["README.md", ".env.example", "src"]
    end
  end

  defp assignment(key, value, separator \\ " = ") do
    key <> separator <> value
  end

  describe "binary?/1" do
    test "detects NUL and invalid UTF-8" do
      assert PublicContent.binary?(<<0, 1, 2>>)
      assert PublicContent.binary?(<<0xFF, 0xFE>>)
      refute PublicContent.binary?("plain text")
    end
  end

  describe "quarantine?/1" do
    test "quarantines a sensitive path" do
      assert PublicContent.quarantine?([%{path: ".env", content: "SAFE=1"}])
    end

    test "quarantines a secret in ordinary text" do
      assert PublicContent.quarantine?([
               %{path: "README.md", content: "token: #{@github_token}"}
             ])
    end

    test "does not quarantine clean or allowed-example files" do
      refute PublicContent.quarantine?([
               %{path: "README.md", content: "# Cadence"},
               %{path: ".env.example", content: "TOKEN=placeholder"}
             ])
    end
  end
end
