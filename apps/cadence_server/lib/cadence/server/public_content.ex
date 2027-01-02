defmodule Cadence.Server.PublicContent do
  @moduledoc """
  Server-side filtering for content exposed to anonymous visitors.

  This is best-effort defense-in-depth: it hides obviously sensitive paths and
  redacts high-confidence token patterns before content reaches the browser. It
  never logs matched values or file content.
  """

  @patterns [
    %{
      name: :private_key,
      # Real PEM/OpenSSH private keys have large base64 bodies; short test
      # fixtures like `c2VjcmV0` are not treated as key material.
      regex: ~r/-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]{64,}?-----END [A-Z ]*PRIVATE KEY-----/
    },
    %{name: :aws_access_key, regex: ~r/\bAKIA[0-9A-Z]{16}\b/},
    %{name: :github_token, regex: ~r/\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}\b/},
    %{name: :github_pat, regex: ~r/\bgithub_pat_[A-Za-z0-9_]{20,}\b/},
    %{name: :gitlab_token, regex: ~r/\bglpat-[A-Za-z0-9\-_]{20,}\b/},
    %{name: :slack_token, regex: ~r/\bxox[baprs]-[A-Za-z0-9-]{10,}\b/},
    %{name: :stripe_live_key, regex: ~r/\b(?:sk|rk)_live_[A-Za-z0-9]{16,}\b/},
    %{name: :anthropic_key, regex: ~r/\bsk-ant-[A-Za-z0-9\-_]{20,}\b/},
    %{name: :openai_key, regex: ~r/\bsk-(?!ant-)(?:proj-)?[A-Za-z0-9_-]{20,}\b/},
    %{name: :google_api_key, regex: ~r/\bAIza[0-9A-Za-z\-_]{35}\b/},
    %{
      name: :jwt,
      regex: ~r/\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b/
    },
    %{
      name: :generic_assignment,
      # Quoted literals may contain any non-quote character (punctuation,
      # spaces, and all-letter passphrases included); JSON-style quoted keys
      # are accepted. Unquoted literals must include a digit/symbol and must
      # not look like a field access or call (`System.get_env`,
      # `proposal.token`, `TOTP.format_secret(...)`).
      regex:
        ~r/(?<![A-Za-z0-9_])(?:api[_-]?key|secret[_-]?access[_-]?key|access[_-]?key(?:[_-]?id)?|secret|token|password|passwd|pwd|client[_-]?secret)(?![A-Za-z0-9])["']?[ \t]*[:=][ \t]*(?:"[^"\n]{12,}"|'[^'\n]{12,}'|[A-Za-z0-9_\-\/+=!@#$%^&*]{12,}(?![A-Za-z0-9_\-.=()\/]))/i
    },
    %{
      name: :generic_assignment,
      # Env-style keys ending in a keyword (`OPENAI_API_KEY=`,
      # `DATABASE_PASSWORD=`, `AWS_SECRET_ACCESS_KEY=`). Restricted to `=`
      # unless the full uppercase env name is present, so Elixir map fields
      # such as `proposal_token:` or `totp_secret:` do not match.
      regex:
        ~r/(?<=_)(?:api[_-]?key|secret[_-]?access[_-]?key|access[_-]?key(?:[_-]?id)?|secret|token|password|passwd|pwd|client[_-]?secret)(?![A-Za-z0-9_])["']?[ \t]*=[ \t]*(?:"[^"\n]{12,}"|'[^'\n]{12,}'|[A-Za-z0-9_\-\/+=!@#$%^&*]{12,}(?![A-Za-z0-9_\-.=()\/]))/i
    },
    %{
      name: :generic_assignment,
      regex:
        ~r/(?<![A-Za-z0-9])[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)*_(?:API[_-]?KEY|SECRET[_-]?ACCESS[_-]?KEY|ACCESS[_-]?KEY(?:[_-]?ID)?|SECRET|TOKEN|PASSWORD|PASSWD|PWD|CLIENT[_-]?SECRET)(?![A-Z0-9_])["']?[ \t]*[:=][ \t]*(?:"[^"\n]{12,}"|'[^'\n]{12,}'|[A-Za-z0-9_\-\/+=!@#$%^&*]{12,}(?![A-Za-z0-9_\-.=()\/]))/
    }
  ]

  @sensitive_basename_patterns [
    ~r/\.env($|\.)/i,
    ~r/\.(pem|key|p12|pfx|jks|keystore)$/i,
    ~r/^id_(rsa|dsa|ecdsa|ed25519)/i,
    ~r/\.ppk$/i,
    ~r/^\.npmrc$/i,
    ~r/^\.pypirc$/i,
    ~r/^\.netrc$/i,
    ~r/^\.git-credentials$/i,
    ~r/\.secrets?$/i
  ]

  @secret_named_file_pattern ~r/^(?:secrets?|credentials)(?:$|\.)/i

  # A file named `secrets.ex` or `credentials.lua` is ordinary source code; a
  # file named `secrets.yml` / `.env` is still treated as secret-bearing.
  @code_extensions ~w(
    .bash .c .cc .cpp .cs .css .eex .ex .exs .fish .go .h .heex .hpp .html
    .java .js .jsx .kt .leex .lua .md .markdown .mdown .mdx .mkd .mjs .nix
    .php .py .rb .rs .scss .sh .sql .ts .tsx .zsh
  )

  @example_patterns [~r/\.(example|sample|template)$/i]
  @placeholder_suffix_regex ~r/(?:example(?:key)?|placeholder|dummy|redacted|changeme)$/i

  # Exact fixture values and narrow placeholder shapes only: a real value such
  # as `prod-test-AbCd1234567890`, `client-secret-2026`, or
  # `test-password-2026` is not suppressed just because it contains a common
  # word, while the documented test/demo fixtures stay quiet.
  @placeholder_fixtures [
    "correct-horse-battery",
    "sk_live_abc123",
    "a long password",
    "correct horse battery staple",
    "not-the-password",
    "cadence-demo",
    "delete-proposal-token",
    "cad_paste_the_token_here",
    "wjalrxutnfemi/k7mdeng/bpxrficyexamplekey"
  ]

  @placeholder_fixture_regex ~r/^(?:valid[_-])?password[_-]?\d+$/i

  @doc """
  Redact high-confidence secret patterns from `text`.

  Returns `{redacted_text, findings}` where `findings` contains pattern names
  only. Never log the input or output. Invalid UTF-8 is returned unchanged
  (binary files are handled separately).
  """
  @spec redact(String.t()) :: {String.t(), [atom()]}
  def redact(text) when is_binary(text) do
    if String.valid?(text) do
      {redacted, findings} =
        Enum.reduce(@patterns, {text, []}, fn %{name: name, regex: regex}, {acc, findings} ->
          matches = Regex.scan(regex, acc)

          if Enum.any?(matches, fn [match | _rest] -> not placeholder_secret?(name, match) end) do
            replaced =
              Regex.replace(regex, acc, fn match ->
                if placeholder_secret?(name, match), do: match, else: "[REDACTED]"
              end)

            {replaced, [name | findings]}
          else
            {acc, findings}
          end
        end)

      {redacted, findings |> Enum.reverse() |> Enum.uniq()}
    else
      {text, []}
    end
  end

  @doc "Redact a commit message, returning `nil` for `nil`."
  @spec redact_message(String.t() | nil) :: String.t() | nil
  def redact_message(nil), do: nil
  def redact_message(text) when is_binary(text), do: text |> redact() |> elem(0)

  @doc "Return whether `text` contains a high-confidence secret pattern."
  @spec sensitive?(String.t()) :: boolean()
  def sensitive?(text) when is_binary(text), do: text |> findings() != []

  @doc "Return the pattern names detected in `text`."
  @spec findings(String.t()) :: [atom()]
  def findings(text) when is_binary(text), do: text |> redact() |> elem(1)

  @type match :: %{pattern: atom(), start: non_neg_integer(), length: pos_integer()}

  @doc """
  Return non-placeholder secret matches with byte offsets in `text`.

  Callers must treat the offsets as sensitive server-side evidence: never log
  matched values or persist them in incident details. Placeholder fixtures are
  excluded using the same rule as `redact/1`.
  """
  @spec matches(String.t()) :: [match()]
  def matches(text) when is_binary(text) do
    if String.valid?(text) do
      @patterns
      |> Enum.flat_map(fn %{name: name, regex: regex} ->
        regex
        |> Regex.scan(text, return: :index)
        |> Enum.flat_map(fn
          [{start, length} | _captures] ->
            value = binary_part(text, start, length)

            if placeholder_secret?(name, value) do
              []
            else
              [%{pattern: name, start: start, length: length}]
            end

          _other ->
            []
        end)
      end)
      |> Enum.sort_by(fn match -> {match.start, -match.length, match.pattern} end)
    else
      []
    end
  end

  @doc "Return whether a path is a sensitive filename by basename (`.env`, `*.env`, keys, credentials config)."
  @spec sensitive_path?(String.t()) :: boolean()
  def sensitive_path?(path) when is_binary(path) do
    basename = Path.basename(path)

    Enum.any?(@sensitive_basename_patterns, &Regex.match?(&1, basename)) or
      secret_named_file?(basename)
  end

  @doc """
  Return whether a sensitive-looking filename is an allowed example/template.

  Allowed examples are still content-scanned and redacted; they are not
  quarantined solely because of their name.
  """
  @spec allowed_sensitive_path?(String.t()) :: boolean()
  def allowed_sensitive_path?(path) when is_binary(path) do
    basename = Path.basename(path)
    Enum.any?(@example_patterns, &Regex.match?(&1, basename))
  end

  @doc "Filter entries, hiding sensitive paths except allowed examples."
  @spec filter_entries([map()]) :: {[map()], non_neg_integer()}
  def filter_entries(entries) when is_list(entries) do
    {visible, hidden} =
      Enum.split_with(entries, fn entry ->
        not sensitive_path?(entry.path) or allowed_sensitive_path?(entry.path)
      end)

    {visible, length(hidden)}
  end

  @doc "Return whether content is binary (NUL or invalid UTF-8)."
  @spec binary?(binary()) :: boolean()
  def binary?(content) when is_binary(content) do
    not String.valid?(content) or :binary.match(content, <<0>>) != :nomatch
  end

  @doc """
  Return whether a snapshot must be quarantined.

  Quarantine is triggered by a sensitive path that is not an allowed example or
  by a high-confidence secret pattern in any text blob. The caller should also
  quarantine when the snapshot cannot be fully scanned (file/byte caps).
  """
  @spec quarantine?([map()]) :: boolean()
  def quarantine?([]), do: false

  def quarantine?(blobs) when is_list(blobs) do
    Enum.any?(blobs, fn %{path: path, content: content} ->
      (sensitive_path?(path) and not allowed_sensitive_path?(path)) or sensitive?(content)
    end)
  end

  defp secret_named_file?(basename) do
    if Regex.match?(@secret_named_file_pattern, basename) do
      ext = basename |> Path.extname() |> String.downcase()
      ext not in @code_extensions
    else
      false
    end
  end

  defp placeholder_secret?(:private_key, value) do
    down = String.downcase(value)
    Enum.any?(~w(example placeholder redacted dummy), &String.contains?(down, &1))
  end

  defp placeholder_secret?(:generic_assignment, value) do
    case Regex.run(~r/^[^:=]+["']?[:=][ \t]*(.+)$/s, value) do
      [_, raw_rhs] ->
        trimmed = String.trim(raw_rhs)
        quoted? = String.starts_with?(trimmed, "\"") or String.starts_with?(trimmed, "'")
        rhs = trimmed |> String.trim("\"") |> String.trim("'")
        down = String.downcase(rhs)

        # An unquoted RHS that looks like a variable/function/env reference
        # (all letters, or starting with a sigil) is not a literal secret.
        fixture_value?(rhs) or
          Regex.match?(@placeholder_suffix_regex, rhs) or
          String.contains?(rhs, ["\#{", "${", "%{", "<%"]) or
          Regex.match?(~r/^\$?\$[A-Za-z_][A-Za-z0-9_]*$|^\$[A-Za-z_][A-Za-z0-9_]*$/, rhs) or
          String.starts_with?(rhs, "$(") or
          (not quoted? and Regex.match?(~r/^[@$:#%]/, rhs)) or
          (not quoted? and not Regex.match?(~r/[0-9!@#$%^&*+\/=]/, rhs)) or
          Regex.match?(~r/(.)\1{5,}/, rhs) or
          sequential_fixture?(down)

      _other ->
        false
    end
  end

  defp placeholder_secret?(_name, value) when is_binary(value) do
    down = String.downcase(value)

    Regex.match?(@placeholder_suffix_regex, value) or
      Regex.match?(~r/(.)\1{5,}/, value) or
      sequential_fixture?(down)
  end

  defp fixture_value?(rhs) do
    down = String.downcase(rhs)

    down in @placeholder_fixtures or Regex.match?(@placeholder_fixture_regex, down)
  end

  # Test fixtures and docs often use alphabet/number runs in token-shaped
  # strings. Treat a value as a fixture only when at least 55% of its
  # alphanumeric characters belong to runs of eight or more consecutive +1/-1
  # characters; a real value with a short digit run is not suppressed.
  defp sequential_fixture?(value) do
    {closed_runs, current_len, _prev, total} =
      value
      |> String.downcase()
      |> String.to_charlist()
      |> Enum.reduce({[], 0, nil, 0}, fn ch, {runs, run, prev, total} ->
        if alphanumeric?(ch) do
          cond do
            run == 0 ->
              {runs, 1, ch, total + 1}

            ch == prev + 1 or ch == prev - 1 ->
              {runs, run + 1, ch, total + 1}

            true ->
              {[run | runs], 1, ch, total + 1}
          end
        else
          {[run | runs], 0, nil, total}
        end
      end)

    runs = [current_len | closed_runs]
    covered = runs |> Enum.filter(&(&1 >= 8)) |> Enum.sum()
    total > 0 and covered >= 8 and covered / total >= 0.55
  end

  defp alphanumeric?(ch), do: ch in ?a..?z or ch in ?0..?9
end
