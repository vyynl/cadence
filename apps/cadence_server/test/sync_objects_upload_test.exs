defmodule Cadence.ServerWeb.SyncObjectsUploadTest do
  use Cadence.ServerWeb.ConnCase, async: false

  import Phoenix.ConnTest
  import Plug.Conn

  alias Cadence.Server.{Accounts, ProjectGit, Repo}
  alias Cadence.Server.Accounts.User
  alias Cadence.Shared.{GitStore, Membership, Node, Project}

  @author %{name: "Upload Test", email: "upload@example.com"}

  setup do
    user = seed_user("owner")
    project = insert_project(user)
    insert_membership(user, project, :owner)
    {:ok, api_key} = Accounts.create_api_key(user, "upload-test")

    on_exit(fn -> File.rm_rf!(ProjectGit.path(project.id)) end)

    %{
      user: user,
      project: project,
      plaintext: api_key.__metadata__.plaintext_api_key
    }
  end

  describe "POST /sync/objects batch" do
    test "imports complete objects and is idempotent", %{
      conn: conn,
      project: project,
      plaintext: plaintext
    } do
      other = bare_repo("batch-source")
      blob = GitStore.write_blob(other, "hello batch\n")

      tree =
        GitStore.write_tree(other, [%{name: "a.txt", mode: "100644", type: :blob, ref: blob}])

      commit = GitStore.write_commit(other, tree, [], @author, "batch")
      {:ok, objects} = GitStore.objects_from(other, commit)

      payload = %{
        "project_id" => project.id,
        "objects" => encode_objects(objects)
      }

      response = conn |> authed(plaintext) |> post_json("/sync/objects", payload)
      assert json_response(response, 200) == %{"stored" => 3}

      store = ProjectGit.open(project.id)
      assert GitStore.read_commit(store, commit).tree == tree
      assert GitStore.read_blob(store, blob) == "hello batch\n"

      repeat = authed_conn(plaintext) |> post_json("/sync/objects", payload)
      assert json_response(repeat, 200) == %{"stored" => 3}
    end

    test "refuses viewers and non-members", %{
      conn: conn,
      project: project,
      plaintext: plaintext
    } do
      viewer = seed_user("viewer")
      insert_membership(viewer, project, :viewer)
      {:ok, viewer_key} = Accounts.create_api_key(viewer, "viewer-upload")

      response =
        conn
        |> authed(viewer_key.__metadata__.plaintext_api_key)
        |> post_json("/sync/objects", %{"project_id" => project.id, "objects" => []})

      assert json_response(response, 403)["error"] == "not a project member"

      outsider = seed_user("outsider")
      {:ok, outsider_key} = Accounts.create_api_key(outsider, "outsider-upload")

      response =
        conn
        |> authed(outsider_key.__metadata__.plaintext_api_key)
        |> post_json("/sync/objects", %{"project_id" => project.id, "objects" => []})

      assert json_response(response, 403)["error"] == "not a project member"

      # An unknown project is refused before parsing object data.
      response =
        conn
        |> authed(plaintext)
        |> post_json("/sync/objects", %{"project_id" => Ecto.UUID.generate(), "objects" => []})

      assert json_response(response, 404)["error"] == "project not found"
    end
  end

  describe "POST /sync/objects chunks" do
    test "reassembles an oversized object only after the final chunk", %{
      conn: conn,
      project: project,
      plaintext: plaintext
    } do
      payload = String.duplicate("chunked payload ", 300)
      source = bare_repo("chunk-source")
      sha = GitStore.write_blob(source, payload)
      store = ProjectGit.open(project.id)

      assert GitStore.read_blob(store, sha) == nil

      chunks = split_chunks(payload, 700)
      upload_id = String.duplicate("c", 32)

      partial =
        conn
        |> authed(plaintext)
        |> post_json(
          "/sync/objects",
          chunk_payload(project.id, upload_id, sha, "blob", 0, length(chunks), Enum.at(chunks, 0))
        )

      assert json_response(partial, 200) == %{"stored" => 0, "complete" => false}
      assert GitStore.read_blob(store, sha) == nil

      Enum.reduce(Enum.with_index(Enum.drop(chunks, 1), 1), nil, fn {chunk, index}, _acc ->
        response =
          conn
          |> authed(plaintext)
          |> post_json(
            "/sync/objects",
            chunk_payload(
              project.id,
              upload_id,
              sha,
              "blob",
              index,
              length(chunks),
              chunk
            )
          )

        if index == length(chunks) - 1 do
          assert json_response(response, 200) == %{"stored" => 1, "complete" => true}
        else
          assert json_response(response, 200) == %{"stored" => 0, "complete" => false}
        end
      end)

      assert GitStore.read_blob(store, sha) == payload

      repeat =
        conn
        |> authed(plaintext)
        |> post_json(
          "/sync/objects",
          chunk_payload(project.id, String.duplicate("d", 32), sha, "blob", 0, 1, payload)
        )

      assert json_response(repeat, 200) == %{"stored" => 0, "complete" => true}
    end

    test "refuses malformed chunks and mismatched content", %{
      conn: conn,
      project: project,
      plaintext: plaintext
    } do
      sha = String.duplicate("a", 40)
      upload_id = String.duplicate("b", 32)

      invalid_upload =
        conn
        |> authed(plaintext)
        |> post_json("/sync/objects", %{
          "project_id" => project.id,
          "upload_id" => "not-hex",
          "sha" => sha,
          "type" => "blob",
          "index" => 0,
          "total" => 1,
          "data" => Base.encode64("x")
        })

      assert json_response(invalid_upload, 422)["error"] == "invalid object upload"

      invalid_range =
        conn
        |> authed(plaintext)
        |> post_json(
          "/sync/objects",
          chunk_payload(project.id, upload_id, sha, "blob", 2, 2, "x")
        )

      assert json_response(invalid_range, 422)["error"] == "invalid object upload"

      mismatched =
        conn
        |> authed(plaintext)
        |> post_json(
          "/sync/objects",
          chunk_payload(project.id, upload_id, sha, "blob", 0, 1, "does not match")
        )

      assert json_response(mismatched, 422)["error"] == "invalid git objects"
      assert GitStore.read_blob(ProjectGit.open(project.id), sha) == nil
    end

    test "enforces CAD_SYNC_MAX_OBJECT_BYTES and cleans staging", %{
      conn: conn,
      project: project,
      plaintext: plaintext
    } do
      previous = Application.get_env(:cadence_server, :sync_max_object_bytes)
      Application.put_env(:cadence_server, :sync_max_object_bytes, 64)
      on_exit(fn -> restore_env(:sync_max_object_bytes, previous) end)

      payload = String.duplicate("x", 100)
      source = bare_repo("too-big-source")
      sha = GitStore.write_blob(source, payload)

      response =
        conn
        |> authed(plaintext)
        |> post_json(
          "/sync/objects",
          chunk_payload(
            project.id,
            String.duplicate("e", 32),
            sha,
            "blob",
            0,
            1,
            payload
          )
        )

      assert json_response(response, 422)["error"] == "object too large"
      assert GitStore.read_blob(ProjectGit.open(project.id), sha) == nil

      assert File.ls!(Path.join([ProjectGit.path(project.id), "objects", ".incoming"])) == []
    end

    test "enables a metadata-only node push after the closure is uploaded", %{
      conn: conn,
      project: project,
      plaintext: plaintext
    } do
      source = bare_repo("metadata-push-source")
      payload = String.duplicate("big ", 1_000)
      blob = GitStore.write_blob(source, payload)

      tree =
        GitStore.write_tree(source, [%{name: "big.txt", mode: "100644", type: :blob, ref: blob}])

      commit = GitStore.write_commit(source, tree, [], @author, "big")
      {:ok, objects} = GitStore.objects_from(source, commit)

      # Upload the small objects as a batch and split the blob across chunks.
      {blob_objects, small_objects} = Enum.split_with(objects, &(&1.sha == blob))

      assert %{"stored" => stored} =
               conn
               |> authed(plaintext)
               |> post_json("/sync/objects", %{
                 "project_id" => project.id,
                 "objects" => encode_objects(small_objects)
               })
               |> json_response(200)

      assert stored == length(small_objects)

      [blob_object] = blob_objects
      chunks = split_chunks(blob_object.data, 1_000)
      upload_id = String.duplicate("f", 32)

      Enum.each(Enum.with_index(chunks), fn {chunk, index} ->
        response =
          conn
          |> authed(plaintext)
          |> post_json(
            "/sync/objects",
            chunk_payload(
              project.id,
              upload_id,
              blob,
              "blob",
              index,
              length(chunks),
              chunk
            )
          )

        assert %{"complete" => _} = json_response(response, 200)
      end)

      node_id = Ecto.UUID.generate()

      push =
        conn
        |> authed(plaintext)
        |> post_json("/sync/nodes", %{
          "nodes" => [
            %{
              "local_id" => node_id,
              "git_objects" => [],
              "metadata" => %{
                "project_id" => project.id,
                "git_commit_sha" => commit,
                "parents" => [],
                "flags" => ["in-progress"],
                "pinned" => false,
                "message" => "uploaded closure",
                "session_metadata" => %{},
                "created_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
                "docs_state" => "pending"
              }
            }
          ]
        })

      assert %{"mappings" => [%{"local_id" => ^node_id, "cloud_id" => ^node_id}]} =
               json_response(push, 200)

      assert Repo.get(Node, node_id)
      assert GitStore.read_blob(ProjectGit.open(project.id), blob) == payload
    end

    test "accepts executable, symlink, and gitlink tree entries through node push", %{
      conn: conn,
      project: project,
      plaintext: plaintext
    } do
      source = bare_repo("tree-modes-source")
      script = GitStore.write_blob(source, "#!/bin/sh\necho hi\n")
      target = GitStore.write_blob(source, "a.txt")
      gitlink = String.duplicate("a", 40)

      tree =
        GitStore.write_tree(source, [
          %{name: "run.sh", mode: "100755", type: :blob, ref: script},
          %{name: "link", mode: "120000", type: :blob, ref: target},
          %{name: "vendor", mode: "160000", type: :commit, ref: gitlink}
        ])

      commit = GitStore.write_commit(source, tree, [], @author, "modes")
      {:ok, objects} = GitStore.objects_from(source, commit)
      node_id = Ecto.UUID.generate()

      push =
        conn
        |> authed(plaintext)
        |> post_json("/sync/nodes", %{
          "nodes" => [
            %{
              "local_id" => node_id,
              "git_objects" => encode_objects(objects),
              "metadata" => %{
                "project_id" => project.id,
                "git_commit_sha" => commit,
                "parents" => [],
                "flags" => ["imported"],
                "pinned" => false,
                "message" => "git modes",
                "session_metadata" => %{"import" => %{"source" => "git"}},
                "created_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
                "docs_state" => "skipped"
              }
            }
          ]
        })

      assert %{"mappings" => [%{"local_id" => ^node_id}]} = json_response(push, 200)

      store = ProjectGit.open(project.id)
      entries = GitStore.read_tree(store, tree) |> Map.new(&{&1.name, &1})
      assert %{mode: "100755", type: :blob} = entries["run.sh"]
      assert %{mode: "120000", type: :blob} = entries["link"]
      assert %{mode: "160000", type: :commit} = entries["vendor"]
    end
  end

  defp chunk_payload(project_id, upload_id, sha, type, index, total, data) do
    %{
      "project_id" => project_id,
      "upload_id" => upload_id,
      "sha" => sha,
      "type" => type,
      "index" => index,
      "total" => total,
      "data" => Base.encode64(data)
    }
  end

  defp split_chunks(data, size) do
    data
    |> :binary.bin_to_list()
    |> Enum.chunk_every(size)
    |> Enum.map(&:erlang.list_to_binary/1)
  end

  defp encode_objects(objects) do
    Enum.map(objects, fn %{sha: sha, type: type, data: data} ->
      %{"sha" => sha, "type" => Atom.to_string(type), "data" => Base.encode64(data)}
    end)
  end

  defp bare_repo(name) do
    dir =
      Path.join(System.tmp_dir!(), "cadence_upload_#{name}_#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    GitStore.init(dir, bare: true)
  end

  defp authed_conn(plaintext) do
    build_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("authorization", "Bearer #{plaintext}")
  end

  defp authed(conn, plaintext), do: put_req_header(conn, "authorization", "Bearer #{plaintext}")

  defp post_json(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  defp seed_user(label) do
    Ash.Seed.seed!(User, %{
      email: "upload-#{label}-#{System.unique_integer([:positive])}@example.com",
      name: label
    })
  end

  defp insert_project(user) do
    %Project{}
    |> Project.changeset(%{
      name: "Upload",
      slug: "upload-#{System.unique_integer([:positive])}",
      owner_id: user.id
    })
    |> Repo.insert!()
  end

  defp insert_membership(user, project, role) do
    %Membership{}
    |> Membership.changeset(%{
      user_id: user.id,
      project_id: project.id,
      role: role
    })
    |> Repo.insert!()
  end

  defp restore_env(key, nil), do: Application.delete_env(:cadence_server, key)
  defp restore_env(key, value), do: Application.put_env(:cadence_server, key, value)
end
