defmodule Cadence.Daemon.EnvTest do
  use ExUnit.Case, async: false

  alias Cadence.Daemon.Env

  test "sync defaults are local-first" do
    assert Env.sync_enabled?()
    assert Env.sync_channel_enabled?()
    assert Env.sync_request_timeout_ms() == 120_000
    assert Env.sync_union_timeout_ms() == 180_000
    assert Env.sync_interval_ms() == 30_000
    assert Env.sync_retry_backoff_ms() == 30_000
    assert Env.sync_max_attempts() == 10
    assert Env.sync_push_limit() == 100
    assert Env.sync_push_max_bytes() == 33_554_432
    assert Env.sync_req_options() == []
    assert Env.server_url() == nil
    assert Env.sync_socket_url() == nil
    assert Env.auth_token() == nil
  end

  test "watch debounce defaults to 30 minutes and honours its env override" do
    previous = Application.fetch_env(:cadence_daemon, :watch_debounce_ms)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:cadence_daemon, :watch_debounce_ms, value)
        :error -> Application.delete_env(:cadence_daemon, :watch_debounce_ms)
      end
    end)

    Application.delete_env(:cadence_daemon, :watch_debounce_ms)
    assert Env.watch_debounce_ms() == 1_800_000

    Application.put_env(:cadence_daemon, :watch_debounce_ms, 0)
    assert Env.watch_debounce_ms() == 1_800_000

    Application.put_env(:cadence_daemon, :watch_debounce_ms, 1_234)
    assert Env.watch_debounce_ms() == 1_234
  end

  test "derives the websocket URL from the server URL" do
    on_exit(fn -> Application.delete_env(:cadence_daemon, :server_url) end)

    Application.put_env(:cadence_daemon, :server_url, "http://localhost:4000")
    assert Env.sync_socket_url() == "ws://localhost:4000/socket/websocket"

    Application.put_env(:cadence_daemon, :server_url, "https://cadence.example/")
    assert Env.sync_socket_url() == "wss://cadence.example/socket/websocket"
  end

  test "the channel can be disabled independently" do
    on_exit(fn -> Application.delete_env(:cadence_daemon, :sync_channel_enabled) end)

    Application.put_env(:cadence_daemon, :sync_channel_enabled, false)
    refute Env.sync_channel_enabled?()
  end

  test "TLS trust defaults to the system store" do
    assert Env.sync_ca_file() == nil
    assert Env.sync_verify_tls?()
    assert Env.sync_transport_opts() == []
    assert Env.sync_connect_options() == []
  end

  test "a CA file becomes transport options for both clients" do
    on_exit(fn -> Application.delete_env(:cadence_daemon, :sync_ca_file) end)

    Application.put_env(:cadence_daemon, :sync_ca_file, "/etc/corp-ca.pem")

    assert Env.sync_ca_file() == "/etc/corp-ca.pem"
    assert Env.sync_transport_opts() == [cacertfile: "/etc/corp-ca.pem"]
    assert Env.sync_connect_options() == [transport_opts: [cacertfile: "/etc/corp-ca.pem"]]
  end

  test "verification can be disabled and combines with a CA file" do
    on_exit(fn ->
      Enum.each([:sync_ca_file, :sync_verify_tls], &Application.delete_env(:cadence_daemon, &1))
    end)

    Application.put_env(:cadence_daemon, :sync_verify_tls, false)

    refute Env.sync_verify_tls?()
    assert Env.sync_transport_opts() == [verify: :verify_none]

    Application.put_env(:cadence_daemon, :sync_ca_file, "/etc/corp-ca.pem")

    assert Env.sync_transport_opts() == [
             cacertfile: "/etc/corp-ca.pem",
             verify: :verify_none
           ]
  end

  test "a non-positive push byte budget falls back to the default" do
    on_exit(fn -> Application.delete_env(:cadence_daemon, :sync_push_max_bytes) end)

    for value <- [0, -1, :nope] do
      Application.put_env(:cadence_daemon, :sync_push_max_bytes, value)
      assert Env.sync_push_max_bytes() == 33_554_432
    end

    Application.put_env(:cadence_daemon, :sync_push_max_bytes, 1_024)
    assert Env.sync_push_max_bytes() == 1_024
  end

  test "doc automation defaults match the env contract" do
    assert Env.docs_enabled?()
    assert Env.docs_timeout_ms() == 30_000
    assert Env.docs_rate_limit() == 5
    assert Env.docs_rate_scale() == 60_000
    assert Env.docs_retry_attempts() == 3
    assert Env.docs_retry_backoff_ms() == 5_000
    assert Env.docs_max_ops() == 20
    assert Env.docs_max_files() == 200
    assert Env.docs_max_file_bytes() == 262_144
    assert Env.docs_context_bytes() == 65_536
    assert Env.docs_diff_max_bytes() == 32_768
  end

  test "import defaults and fallbacks match the env contract" do
    assert Env.import_max_commits() == 2_000
    assert Env.import_max_blob_bytes() == 8_388_608
    assert Env.import_max_seconds() == 1_800
    refute Env.import_allow_shallow?()
    assert Env.import_push_batch() == 100

    on_exit(fn ->
      for key <- [
            :import_max_commits,
            :import_max_blob_bytes,
            :import_max_seconds,
            :import_allow_shallow,
            :import_push_batch
          ] do
        Application.delete_env(:cadence_daemon, key)
      end
    end)

    Application.put_env(:cadence_daemon, :import_max_commits, 0)
    Application.put_env(:cadence_daemon, :import_max_blob_bytes, 0)
    Application.put_env(:cadence_daemon, :import_max_seconds, -1)
    Application.put_env(:cadence_daemon, :import_allow_shallow, true)
    Application.put_env(:cadence_daemon, :import_push_batch, :nope)

    assert Env.import_max_commits() == 2_000
    assert Env.import_max_blob_bytes() == 0
    assert Env.import_max_seconds() == 1_800
    assert Env.import_allow_shallow?()
    assert Env.import_push_batch() == 100
  end
end
