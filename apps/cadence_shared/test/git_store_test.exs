defmodule Cadence.Shared.GitStoreTest do
  use ExUnit.Case, async: true

  alias Cadence.Shared.GitStore
  alias Cadence.Shared.GitStore.Pack
  alias Cadence.Shared.GitStore.Pack.Index

  setup do
    dir = Path.join(System.tmp_dir!(), "cadence_gitstore_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir, repo: GitStore.init(dir, bare: true)}
  end

  describe "init/2" do
    test "creates the objects directory", %{repo: repo} do
      assert File.dir?(Path.join(repo.home_dir, "objects"))
    end

    test "bare store uses the path directly", %{dir: dir, repo: repo} do
      assert repo.home_dir == Path.expand(dir)
    end

    test "non-bare store nests objects under .git", %{dir: dir} do
      repo = GitStore.init(dir)
      assert repo.home_dir == Path.expand(Path.join(dir, ".git"))
    end

    test "open/2 resolves the same path without creating anything", %{dir: dir} do
      missing = Path.join(dir, "absent")
      repo = GitStore.open(missing, bare: true)

      assert repo.home_dir == Path.expand(missing)
      refute File.exists?(repo.home_dir)
    end
  end

  describe "blob" do
    test "write/read round-trip", %{repo: repo} do
      sha = GitStore.write_blob(repo, "hello world\n")
      assert GitStore.read_blob(repo, sha) == "hello world\n"
    end

    test "produces the canonical git SHA for known content", %{repo: repo} do
      assert GitStore.write_blob(repo, "hello world\n") ==
               "3b18e512dba79e4c8300dd08aeb37f8e728b8dad"
    end

    test "is content-addressed and idempotent", %{repo: repo} do
      a = GitStore.write_blob(repo, "same content")
      b = GitStore.write_blob(repo, "same content")
      assert a == b
    end

    test "read_blob returns nil for a missing object", %{repo: repo} do
      assert GitStore.read_blob(repo, String.duplicate("0", 40)) == nil
    end

    test "read_blob returns nil for malformed or unknown-type objects", %{repo: repo} do
      sha = String.duplicate("1", 40)
      write_raw_object(repo, sha, :zlib.compress("wat 1\0x"))
      assert GitStore.read_blob(repo, sha) == nil

      sha = String.duplicate("2", 40)
      write_raw_object(repo, sha, "not zlib")
      assert GitStore.read_blob(repo, sha) == nil
    end

    test "read_blob returns nil when the header size does not match", %{repo: repo} do
      sha = String.duplicate("3", 40)
      write_raw_object(repo, sha, :zlib.compress("blob 99\0x"))
      assert GitStore.read_blob(repo, sha) == nil
    end
  end

  describe "tree" do
    test "empty tree matches git's canonical empty-tree SHA", %{repo: repo} do
      assert GitStore.write_tree(repo, []) == "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
    end

    test "write/read round-trip", %{repo: repo} do
      blob = GitStore.write_blob(repo, "hi")

      sha =
        GitStore.write_tree(repo, [%{name: "a.txt", mode: "100644", type: :blob, ref: blob}])

      assert GitStore.read_tree(repo, sha) == [
               %{name: "a.txt", mode: "100644", type: :blob, ref: blob}
             ]
    end

    test "sorts directories by name with trailing slash", %{repo: repo} do
      dir_blob = GitStore.write_blob(repo, "dir")
      file_blob = GitStore.write_blob(repo, "file")

      entries = [
        %{name: "z", mode: "100644", type: :blob, ref: file_blob},
        %{name: "a", mode: "40000", type: :tree, ref: dir_blob}
      ]

      sha = GitStore.write_tree(repo, entries)
      assert [%{name: "a"}, %{name: "z"}] = GitStore.read_tree(repo, sha)
    end
  end

  describe "put_files/2" do
    test "writes nested trees from path => content", %{repo: repo} do
      assert {:ok, tree} =
               GitStore.put_files(repo, %{
                 "README.md" => "# hi\n",
                 "src/app.ex" => "defmodule App do\nend\n",
                 "src/nested/deep.txt" => "deep\n"
               })

      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "root")

      assert {:ok, "# hi\n"} = GitStore.read_path(repo, commit, "README.md")
      assert {:ok, "defmodule App do\nend\n"} = GitStore.read_path(repo, commit, "src/app.ex")
      assert {:ok, "deep\n"} = GitStore.read_path(repo, commit, "src/nested/deep.txt")
      assert {:error, :not_found} = GitStore.read_path(repo, commit, "src/missing.txt")
      assert {:error, :not_found} = GitStore.read_path(repo, commit, "nested")
    end

    test "an empty map writes the canonical empty tree", %{repo: repo} do
      assert GitStore.put_files(repo, %{}) ==
               {:ok, "4b825dc642cb6eb9a060e54bf8d69288fbee4904"}
    end

    test "identical content shares one blob", %{repo: repo} do
      assert {:ok, tree} =
               GitStore.put_files(repo, %{"a.txt" => "same", "dir/b.txt" => "same"})

      [%{ref: root_ref}] =
        Enum.filter(GitStore.read_tree(repo, tree), &(&1.name == "a.txt"))

      dir = Enum.find(GitStore.read_tree(repo, tree), &(&1.name == "dir"))
      [%{ref: nested_ref}] = GitStore.read_tree(repo, dir.ref)

      assert root_ref == nested_ref
    end

    test "does not create directories that contain no files", %{repo: repo} do
      assert {:ok, tree} = GitStore.put_files(repo, %{"src/app.ex" => "x"})

      assert [%{name: "src", type: :tree}] = GitStore.read_tree(repo, tree)
    end

    test "rejects unsafe names, non-binary content, and path conflicts", %{repo: repo} do
      assert GitStore.put_files(repo, %{"../escape.txt" => "x"}) == {:error, :unsafe_path}
      assert GitStore.put_files(repo, %{"/abs.txt" => "x"}) == {:error, :unsafe_path}
      assert GitStore.put_files(repo, %{"a//b.txt" => "x"}) == {:error, :unsafe_path}
      assert GitStore.put_files(repo, %{".git/config" => "x"}) == {:error, :unsafe_path}
      assert GitStore.put_files(repo, %{"nested/.git" => "x"}) == {:error, :unsafe_path}
      assert GitStore.put_files(repo, %{"a.txt" => 123}) == {:error, :invalid_content}

      assert GitStore.put_files(repo, %{"a" => "file", "a/b.txt" => "x"}) ==
               {:error, :path_conflict}
    end
  end

  describe "build_tree/2" do
    test "hashes a directory tree and round-trips via read_tree", %{dir: dir, repo: repo} do
      path = Path.join(dir, "src")
      File.mkdir_p!(Path.join(path, "nested"))
      File.write!(Path.join(path, "a.txt"), "top\n")
      File.write!(Path.join(path, "nested/b.txt"), "nested\n")

      sha = GitStore.build_tree(repo, path)
      entries = GitStore.read_tree(repo, sha)

      assert [%{name: "a.txt", type: :blob}, %{name: "nested", type: :tree}] = entries
      nested = Enum.find(entries, &(&1.name == "nested"))
      assert [%{name: "b.txt", type: :blob}] = GitStore.read_tree(repo, nested.ref)
    end

    test "skips symlinks", %{dir: dir, repo: repo} do
      path = Path.join(dir, "src")
      File.mkdir_p!(path)
      File.write!(Path.join(path, "a.txt"), "content")
      File.ln_s!("a.txt", Path.join(path, "link"))

      sha = GitStore.build_tree(repo, path)
      assert [%{name: "a.txt"}] = GitStore.read_tree(repo, sha)
    end

    test "skips ignored names at any depth", %{dir: dir, repo: repo} do
      path = Path.join(dir, "src")
      File.mkdir_p!(Path.join(path, "_build/keep_out"))
      File.mkdir_p!(Path.join(path, "nested/_build"))
      File.write!(Path.join(path, "a.txt"), "top\n")
      File.write!(Path.join(path, "_build/keep_out/junk.beam"), "x")
      File.write!(Path.join(path, "nested/_build/junk.beam"), "x")

      sha = GitStore.build_tree(repo, path, ignore: ["_build"])
      entries = GitStore.read_tree(repo, sha)

      assert [%{name: "a.txt"}, %{name: "nested"}] = entries
      nested = Enum.find(entries, &(&1.name == "nested"))
      assert GitStore.read_tree(repo, nested.ref) == []
    end

    test "always skips .git directories", %{dir: dir, repo: repo} do
      path = Path.join(dir, "src")
      File.mkdir_p!(Path.join(path, ".git/objects"))
      File.write!(Path.join(path, "a.txt"), "top\n")
      File.write!(Path.join(path, ".git/HEAD"), "ref: refs/heads/main\n")

      sha = GitStore.build_tree(repo, path)
      assert [%{name: "a.txt"}] = GitStore.read_tree(repo, sha)
    end

    test "skips ignored basename glob patterns at any depth", %{dir: dir, repo: repo} do
      path = Path.join(dir, "src")
      File.mkdir_p!(Path.join(path, "nested"))
      File.mkdir_p!(Path.join(path, "backups"))
      File.write!(Path.join(path, "a.txt"), "top\n")
      File.write!(Path.join(path, "nested/b.txt"), "nested\n")
      File.write!(Path.join(path, "mise_dev.db"), "db")
      File.write!(Path.join(path, "nested/mise_test.db-wal"), "wal")
      File.write!(Path.join(path, "erl_crash.dump"), "dump")
      File.write!(Path.join(path, "backups/old.db"), "backup")
      File.mkdir_p!(Path.join(path, ".docker-bins"))
      File.write!(Path.join(path, ".docker-bins/tool"), "big")

      sha =
        GitStore.build_tree(repo, path,
          ignore: ["*.db*", "erl_crash.dump", "backups", ".docker-bins"]
        )

      assert [%{name: "a.txt"}, %{name: "nested"}] = GitStore.read_tree(repo, sha)
      nested = Enum.find(GitStore.read_tree(repo, sha), &(&1.name == "nested"))
      assert [%{name: "b.txt"}] = GitStore.read_tree(repo, nested.ref)
    end
  end

  describe "commit" do
    test "write/read round-trip preserves tree, parents, author, and message", %{repo: repo} do
      tree = GitStore.write_tree(repo, [])
      author = %{name: "Ada", email: "ada@example.com"}

      sha = GitStore.write_commit(repo, tree, [], author, "initial")
      commit = GitStore.read_commit(repo, sha)

      assert commit.tree == tree
      assert commit.parent == []
      assert commit.message == "initial"
      assert commit.author.name == "Ada"
      assert commit.author.email == "ada@example.com"
      assert commit.hash == sha
    end

    test "stores multiple parents in order", %{repo: repo} do
      tree = GitStore.write_tree(repo, [])
      author = %{name: "a", email: "a@b"}

      root = GitStore.write_commit(repo, tree, [], author, "root")
      child = GitStore.write_commit(repo, tree, [root], author, "child")

      assert GitStore.read_commit(repo, child).parent == [root]
    end
  end

  describe "read_path/3" do
    setup %{dir: dir, repo: repo} do
      tree =
        build_file_tree(repo, Path.join(dir, "read_path"), %{
          "README.md" => "# Cadence\n",
          "docs/guide.md" => "nested\n"
        })

      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "root")
      %{commit: commit}
    end

    test "reads a root file", %{repo: repo, commit: commit} do
      assert GitStore.read_path(repo, commit, "README.md") == {:ok, "# Cadence\n"}
    end

    test "reads a nested file", %{repo: repo, commit: commit} do
      assert GitStore.read_path(repo, commit, "docs/guide.md") == {:ok, "nested\n"}
    end

    test "returns :not_found for missing files and commits", %{repo: repo, commit: commit} do
      assert GitStore.read_path(repo, commit, "docs/missing.md") == {:error, :not_found}
      assert GitStore.read_path(repo, commit, "missing/file.md") == {:error, :not_found}

      assert GitStore.read_path(repo, String.duplicate("0", 40), "README.md") ==
               {:error, :not_found}
    end

    test "returns :not_a_file for directory paths", %{repo: repo, commit: commit} do
      assert GitStore.read_path(repo, commit, "docs") == {:error, :not_a_file}
    end

    test "rejects unsafe path input", %{repo: repo, commit: commit} do
      for path <- ["../README.md", "/etc/passwd", "docs//guide.md", "docs\\guide.md", "."] do
        assert GitStore.read_path(repo, commit, path) == {:error, :unsafe_path}
      end
    end

    test "enforces the byte cap", %{repo: repo, commit: commit} do
      assert GitStore.read_path(repo, commit, "README.md", max_bytes: 3) ==
               {:error, :too_large}

      assert GitStore.read_path(repo, commit, "README.md", max_bytes: 10) ==
               {:ok, "# Cadence\n"}
    end
  end

  describe "list_path/4" do
    setup %{dir: dir, repo: repo} do
      tree =
        build_file_tree(repo, Path.join(dir, "list_path"), %{
          "README.md" => "# Cadence\n",
          "docs/guide.md" => "nested\n",
          "docs/extra.txt" => "extra\n"
        })

      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "root")
      %{commit: commit}
    end

    test "lists the root with directories first", %{repo: repo, commit: commit} do
      assert {:ok, entries, false} = GitStore.list_path(repo, commit, "")

      assert Enum.map(entries, & &1.name) == ["docs", "README.md"]
      assert Enum.map(entries, & &1.type) == [:tree, :blob]
      assert Enum.map(entries, & &1.path) == ["docs", "README.md"]
    end

    test "lists a nested directory", %{repo: repo, commit: commit} do
      assert {:ok, entries, false} = GitStore.list_path(repo, commit, "docs")

      assert Enum.map(entries, & &1.path) == ["docs/extra.txt", "docs/guide.md"]
      assert Enum.all?(entries, &(&1.type == :blob))
    end

    test "returns errors for missing, file, and unsafe paths", %{repo: repo, commit: commit} do
      assert GitStore.list_path(repo, commit, "missing") == {:error, :not_found}
      assert GitStore.list_path(repo, commit, "README.md") == {:error, :not_a_directory}
      assert GitStore.list_path(repo, commit, "../docs") == {:error, :unsafe_path}
      assert GitStore.list_path(repo, String.duplicate("0", 40), "") == {:error, :not_found}
    end

    test "caps entries and reports truncation", %{repo: repo, commit: commit} do
      assert {:ok, entries, true} = GitStore.list_path(repo, commit, "", max_entries: 1)
      assert length(entries) == 1
    end
  end

  describe "walk_blobs/3" do
    setup %{dir: dir, repo: repo} do
      tree =
        build_file_tree(repo, Path.join(dir, "walk"), %{
          "README.md" => "# Cadence\n",
          "docs/guide.md" => "nested\n"
        })

      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "root")
      %{commit: commit}
    end

    test "returns every blob with path and content", %{repo: repo, commit: commit} do
      assert {:ok, blobs} = GitStore.walk_blobs(repo, commit)

      assert Enum.map(blobs, &{&1.path, &1.content}) == [
               {"README.md", "# Cadence\n"},
               {"docs/guide.md", "nested\n"}
             ]

      assert Enum.all?(blobs, &(&1.size == byte_size(&1.content)))
    end

    test "keeps walking after a directory entry", %{repo: repo, dir: dir} do
      # Git sorts a tree before sibling blobs whose names sort later; an earlier
      # implementation returned the subtree result and dropped the rest.
      tree =
        build_file_tree(repo, Path.join(dir, "walk-order"), %{
          "actions/manifest.json" => "{}",
          "config.txt" => "token: test\n",
          "z.txt" => "z\n"
        })

      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "order")

      assert {:ok, blobs} = GitStore.walk_blobs(repo, commit)

      assert Enum.map(blobs, & &1.path) == [
               "actions/manifest.json",
               "config.txt",
               "z.txt"
             ]
    end

    test "enforces file and byte caps", %{repo: repo, commit: commit} do
      assert GitStore.walk_blobs(repo, commit, max_files: 1) == {:error, :too_many_files}
      assert GitStore.walk_blobs(repo, commit, max_bytes: 3) == {:error, :too_many_bytes}
    end

    test "rejects non-commits and missing commits", %{repo: repo} do
      blob = GitStore.write_blob(repo, "not a commit")
      assert GitStore.walk_blobs(repo, blob) == {:error, :not_a_commit}

      assert GitStore.walk_blobs(repo, String.duplicate("0", 40)) ==
               {:error, :missing_object}
    end
  end

  describe "checkout/3" do
    test "materializes the tree at a commit into a directory", %{dir: dir, repo: repo} do
      path = Path.join(dir, "work")
      File.mkdir_p!(Path.join(path, "sub"))
      File.write!(Path.join(path, "top.txt"), "top content\n")
      File.write!(Path.join(path, "sub/inner.txt"), "inner content\n")

      tree = GitStore.build_tree(repo, path)
      sha = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "snapshot")

      dest = Path.join(dir, "checkout")
      :ok = GitStore.checkout(repo, sha, dest)

      assert File.read!(Path.join(dest, "top.txt")) == "top content\n"
      assert File.read!(Path.join(dest, "sub/inner.txt")) == "inner content\n"
    end

    test "raises for a non-commit SHA", %{dir: dir, repo: repo} do
      assert_raise ArgumentError, fn ->
        GitStore.checkout(repo, String.duplicate("0", 40), Path.join(dir, "x"))
      end
    end

    test "rejects path-traversal tree entry names", %{dir: dir, repo: repo} do
      blob = GitStore.write_blob(repo, "evil")

      tree =
        GitStore.write_tree(repo, [
          %{name: "../escape", mode: "100644", type: :blob, ref: blob}
        ])

      sha = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "x")

      assert_raise ArgumentError, fn ->
        GitStore.checkout(repo, sha, Path.join(dir, "dest"))
      end

      refute File.exists?(Path.join(dir, "escape"))
    end
  end

  test "full round-trip: build_tree -> commit -> checkout", %{dir: dir, repo: repo} do
    path = Path.join(dir, "project")
    File.mkdir_p!(path)
    File.write!(Path.join(path, "README.md"), "# Cadence\n")

    tree = GitStore.build_tree(repo, path)

    commit =
      GitStore.write_commit(repo, tree, [], %{name: "Ada", email: "ada@example.com"}, "init")

    dest = Path.join(dir, "restored")
    :ok = GitStore.checkout(repo, commit, dest)
    assert File.read!(Path.join(dest, "README.md")) == "# Cadence\n"
  end

  describe "diff_trees/3" do
    test "detects added, modified, deleted, and unchanged files", %{dir: dir, repo: repo} do
      old_tree =
        build_file_tree(repo, Path.join(dir, "old"), %{
          "a.txt" => "one\n",
          "b.txt" => "same\n",
          "del.txt" => "x\n"
        })

      new_tree =
        build_file_tree(repo, Path.join(dir, "new"), %{
          "a.txt" => "changed\n",
          "b.txt" => "same\n",
          "new.txt" => "y\n"
        })

      changes = GitStore.diff_trees(repo, old_tree, new_tree)

      assert %{path: "a.txt", status: :modified, new_content: "changed\n"} =
               Enum.find(changes, &(&1.path == "a.txt"))

      assert %{path: "new.txt", status: :added} = Enum.find(changes, &(&1.path == "new.txt"))

      assert %{path: "del.txt", status: :deleted, old_content: "x\n"} =
               Enum.find(changes, &(&1.path == "del.txt"))

      refute Enum.find(changes, &(&1.path == "b.txt"))
    end

    test "treats a nil old tree as a root commit (all added)", %{dir: dir, repo: repo} do
      new_tree = build_file_tree(repo, Path.join(dir, "new"), %{"a.txt" => "x\n"})
      assert [%{path: "a.txt", status: :added}] = GitStore.diff_trees(repo, nil, new_tree)
    end

    test "handles nested directories", %{dir: dir, repo: repo} do
      old_tree = build_file_tree(repo, Path.join(dir, "old"), %{"sub/a.txt" => "old\n"})

      new_tree =
        build_file_tree(repo, Path.join(dir, "new"), %{
          "sub/a.txt" => "new\n",
          "sub/b.txt" => "extra\n"
        })

      changes = GitStore.diff_trees(repo, old_tree, new_tree)
      paths = changes |> Enum.map(& &1.path) |> Enum.sort()

      assert paths == ["sub/a.txt", "sub/b.txt"]
      assert %{status: :modified} = Enum.find(changes, &(&1.path == "sub/a.txt"))
      assert %{status: :added} = Enum.find(changes, &(&1.path == "sub/b.txt"))
    end

    test "raises a clear error when a referenced tree is missing", %{dir: dir, repo: repo} do
      new_tree = build_file_tree(repo, Path.join(dir, "new"), %{"a.txt" => "x\n"})

      assert_raise ArgumentError, ~r/missing tree object/, fn ->
        GitStore.diff_trees(repo, String.duplicate("0", 40), new_tree)
      end
    end

    test "ignores submodule gitlinks in tree diffs", %{repo: repo} do
      blob = GitStore.write_blob(repo, "hello\n")

      tree =
        GitStore.write_tree(repo, [
          %{name: "a.txt", mode: "100644", type: :blob, ref: blob},
          %{
            name: "vendor",
            mode: "160000",
            type: :commit,
            ref: String.duplicate("a", 40)
          }
        ])

      assert [%{path: "a.txt", status: :added}] = GitStore.diff_trees(repo, nil, tree)
    end
  end

  describe "object transfer" do
    test "objects_from/2 returns the commit, tree, and reachable blobs", %{dir: dir, repo: repo} do
      tree =
        build_file_tree(repo, Path.join(dir, "src"), %{
          "a.txt" => "a\n",
          "sub/b.txt" => "b\n"
        })

      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "root")

      assert {:ok, objects} = GitStore.objects_from(repo, commit)
      assert [%{sha: ^commit, type: :commit}] = Enum.take(objects, 1)

      shas = Enum.map(objects, & &1.sha)
      assert Enum.uniq(shas) == shas
      assert Enum.any?(objects, &(&1.sha == tree and &1.type == :tree))
      assert Enum.count(objects, &(&1.type == :blob)) == 2
    end

    test "objects_from/2 deduplicates shared blobs", %{dir: dir, repo: repo} do
      tree =
        build_file_tree(repo, Path.join(dir, "src"), %{
          "a.txt" => "same\n",
          "b.txt" => "same\n"
        })

      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "root")

      assert {:ok, objects} = GitStore.objects_from(repo, commit)
      assert Enum.count(objects, &(&1.type == :blob)) == 1
    end

    test "objects_from/2 rejects missing objects and non-commits", %{repo: repo} do
      assert {:error, :missing_object} =
               GitStore.objects_from(repo, String.duplicate("0", 40))

      blob = GitStore.write_blob(repo, "not a commit")
      assert {:error, :not_a_commit} = GitStore.objects_from(repo, blob)
    end

    test "import_objects/2 round-trips into an empty store", %{dir: dir, repo: repo} do
      tree =
        build_file_tree(repo, Path.join(dir, "src"), %{
          "README.md" => "# Cadence\n",
          "sub/a.txt" => "nested\n"
        })

      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "root")
      assert {:ok, objects} = GitStore.objects_from(repo, commit)

      target = GitStore.init(Path.join(dir, "target"), bare: true)
      assert :ok = GitStore.import_objects(target, objects)

      assert GitStore.read_commit(target, commit).tree == tree

      dest = Path.join(dir, "restored")
      :ok = GitStore.checkout(target, commit, dest)
      assert File.read!(Path.join(dest, "README.md")) == "# Cadence\n"
      assert File.read!(Path.join(dest, "sub/a.txt")) == "nested\n"
    end

    test "import_objects/2 is idempotent", %{dir: dir, repo: repo} do
      tree = build_file_tree(repo, Path.join(dir, "src"), %{"a.txt" => "a\n"})
      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "root")
      assert {:ok, objects} = GitStore.objects_from(repo, commit)

      target = GitStore.init(Path.join(dir, "target"), bare: true)
      assert :ok = GitStore.import_objects(target, objects)
      assert :ok = GitStore.import_objects(target, objects)
    end

    test "import_objects/2 accepts executable, symlink, and gitlink tree entries", %{
      dir: dir,
      repo: repo
    } do
      script = GitStore.write_blob(repo, "#!/bin/sh\necho hi\n")
      target = GitStore.write_blob(repo, "a.txt")
      gitlink = String.duplicate("a", 40)

      tree =
        GitStore.write_tree(repo, [
          %{name: "run.sh", mode: "100755", type: :blob, ref: script},
          %{name: "link", mode: "120000", type: :blob, ref: target},
          %{name: "vendor", mode: "160000", type: :commit, ref: gitlink}
        ])

      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "modes")
      assert {:ok, objects} = GitStore.objects_from(repo, commit)
      refute Enum.any?(objects, &(&1.sha == gitlink))

      imported = GitStore.init(Path.join(dir, "modes-target"), bare: true)
      assert :ok = GitStore.import_objects(imported, objects)

      entries = GitStore.read_tree(imported, tree) |> Map.new(&{&1.name, &1})
      assert %{mode: "100755", type: :blob, ref: ^script} = entries["run.sh"]
      assert %{mode: "120000", type: :blob, ref: ^target} = entries["link"]
      assert %{mode: "160000", type: :commit, ref: ^gitlink} = entries["vendor"]
      assert {:ok, "#!/bin/sh\necho hi\n"} = GitStore.read_path(imported, commit, "run.sh")

      dest = Path.join(dir, "modes-checkout")
      assert :ok = GitStore.checkout(imported, commit, dest)
      assert File.read!(Path.join(dest, "run.sh")) == "#!/bin/sh\necho hi\n"
      refute File.exists?(Path.join(dest, "vendor"))
    end

    test "import_objects/2 rejects unsupported tree modes", %{repo: repo} do
      blob = GitStore.write_blob(repo, "x")

      bad_mode =
        GitStore.write_tree(repo, [
          %{name: "a.txt", mode: "100664", type: :blob, ref: blob}
        ])

      assert {:ok, {:tree, data}} = GitStore.read_raw(repo, bad_mode)

      assert {:error, {:invalid_payload, ^bad_mode, {:invalid_tree_mode, "100664"}}} =
               GitStore.import_objects(repo, [%{sha: bad_mode, type: :tree, data: data}])
    end

    test "import_objects/2 rejects a SHA mismatch", %{dir: dir, repo: repo} do
      tree = build_file_tree(repo, Path.join(dir, "src"), %{"a.txt" => "a\n"})
      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "root")
      assert {:ok, [object | _]} = GitStore.objects_from(repo, commit)

      assert {:error, {:sha_mismatch, _}} =
               GitStore.import_objects(GitStore.init(Path.join(dir, "bad"), bare: true), [
                 %{object | data: object.data <> "tampered"}
               ])
    end

    test "import_objects/2 rejects unknown types and malformed payloads", %{dir: dir, repo: repo} do
      target = GitStore.init(Path.join(dir, "target"), bare: true)
      sha = String.duplicate("a", 40)

      assert {:error, {:invalid_type, :wat}} =
               GitStore.import_objects(target, [%{sha: sha, type: :wat, data: "x"}])

      bad_tree_sha = GitStore.write_raw(repo, :tree, "not a tree")

      assert {:error, {:invalid_payload, ^bad_tree_sha, :malformed_tree}} =
               GitStore.import_objects(target, [
                 %{sha: bad_tree_sha, type: :tree, data: "not a tree"}
               ])

      bad_commit_sha = GitStore.write_raw(repo, :commit, "not a commit")

      assert {:error, {:invalid_payload, ^bad_commit_sha, :malformed_commit}} =
               GitStore.import_objects(target, [
                 %{sha: bad_commit_sha, type: :commit, data: "not a commit"}
               ])
    end

    test "write_raw/3 and has_object?/2", %{repo: repo} do
      sha = GitStore.write_raw(repo, :blob, "hello world\n")

      assert sha == "3b18e512dba79e4c8300dd08aeb37f8e728b8dad"
      assert GitStore.has_object?(repo, sha)
      refute GitStore.has_object?(repo, String.duplicate("0", 40))
      refute GitStore.has_object?(repo, "short")
    end
  end

  describe "merge_files/3" do
    test "overlays files onto an existing tree and preserves siblings", %{repo: repo} do
      {:ok, tree} = GitStore.put_files(repo, %{"README.md" => "old", "docs/a.md" => "a"})

      {:ok, merged} =
        GitStore.merge_files(repo, tree, %{"README.md" => "new", "docs/b.md" => "b"})

      commit = GitStore.write_commit(repo, merged, [], %{name: "t", email: "t@e"}, "docs")

      assert {:ok, "new"} = GitStore.read_path(repo, commit, "README.md")
      assert {:ok, "a"} = GitStore.read_path(repo, commit, "docs/a.md")
      assert {:ok, "b"} = GitStore.read_path(repo, commit, "docs/b.md")
    end

    test "creates nested directories for new paths", %{repo: repo} do
      {:ok, tree} = GitStore.put_files(repo, %{"README.md" => "old"})

      {:ok, merged} =
        GitStore.merge_files(repo, tree, %{"docs/guides/api.md" => "# API"})

      commit = GitStore.write_commit(repo, merged, [], %{name: "t", email: "t@e"}, "docs")

      assert {:ok, "# API"} = GitStore.read_path(repo, commit, "docs/guides/api.md")
    end

    test "rejects unsafe paths and .git segments", %{repo: repo} do
      {:ok, tree} = GitStore.put_files(repo, %{"README.md" => "old"})

      assert GitStore.merge_files(repo, tree, %{"../escape.md" => "x"}) ==
               {:error, :unsafe_path}

      assert GitStore.merge_files(repo, tree, %{".git/config" => "x"}) ==
               {:error, :unsafe_path}
    end

    test "rejects file/directory conflicts", %{repo: repo} do
      {:ok, tree} = GitStore.put_files(repo, %{"a" => "file"})

      assert GitStore.merge_files(repo, tree, %{"a/b" => "x"}) == {:error, :path_conflict}

      {:ok, tree} = GitStore.put_files(repo, %{"a/b" => "x"})
      assert GitStore.merge_files(repo, tree, %{"a" => "file"}) == {:error, :path_conflict}
    end

    test "returns missing_object for an unknown tree", %{repo: repo} do
      assert GitStore.merge_files(repo, String.duplicate("0", 40), %{"a" => "x"}) ==
               {:error, :missing_object}
    end

    test "rejects non-map file input", %{repo: repo} do
      {:ok, tree} = GitStore.put_files(repo, %{"README.md" => "old"})
      assert GitStore.merge_files(repo, tree, nil) == {:error, :invalid_content}
    end
  end

  describe "packs" do
    test "pack_objects/3 writes a pack that serves every read path", %{dir: dir, repo: repo} do
      tree =
        build_file_tree(repo, Path.join(dir, "src"), %{
          "README.md" => "# Cadence\n",
          "lib/a.ex" => "defmodule A do\nend\n"
        })

      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "root")
      assert {:ok, objects} = GitStore.objects_from(repo, commit)

      assert {:ok, info} = GitStore.pack_objects(repo, objects)
      assert File.exists?(info.pack_path)
      assert File.exists?(info.idx_path)
      assert info.objects == length(objects)
      assert length(GitStore.packs(repo)) == 1
      assert GitStore.has_object?(repo, commit)

      Enum.each(objects, &remove_loose!(repo, &1.sha))
      refute loose_file?(repo, commit)

      assert %{tree: ^tree} = GitStore.read_commit(repo, commit)
      assert GitStore.read_tree(repo, tree) != nil
      assert {:ok, "# Cadence\n"} = GitStore.read_path(repo, commit, "README.md")
      assert {:ok, entries, false} = GitStore.list_path(repo, commit, "")
      assert Enum.map(entries, & &1.path) |> Enum.sort() == ["README.md", "lib"]

      assert {:ok, blobs} = GitStore.walk_blobs(repo, commit)
      assert Enum.map(blobs, & &1.path) == ["README.md", "lib/a.ex"]

      assert {:ok, repacked} = GitStore.objects_from(repo, commit)

      assert Enum.map(repacked, & &1.sha) |> Enum.sort() ==
               Enum.map(objects, & &1.sha) |> Enum.sort()

      changes = GitStore.diff_trees(repo, nil, tree)
      assert Enum.any?(changes, &(&1.path == "README.md" and &1.new_content == "# Cadence\n"))

      dest = Path.join(dir, "checkout")
      assert :ok = GitStore.checkout(repo, commit, dest)
      assert File.read!(Path.join(dest, "README.md")) == "# Cadence\n"
      assert File.read!(Path.join(dest, "lib/a.ex")) == "defmodule A do\nend\n"
    end

    test "packing the same objects twice is idempotent", %{repo: repo} do
      tree = GitStore.write_tree(repo, [])
      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "root")
      {:ok, objects} = GitStore.objects_from(repo, commit)

      assert {:ok, first} = GitStore.pack_objects(repo, objects)
      assert {:ok, second} = GitStore.pack_objects(repo, objects)
      assert first.name == second.name
      assert pack_files(repo) == [first.pack_path]
    end

    test "a loose object written after packing is still readable", %{repo: repo} do
      packed = GitStore.write_blob(repo, "packed content")

      tree =
        GitStore.write_tree(repo, [%{name: "a.txt", mode: "100644", type: :blob, ref: packed}])

      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "root")
      {:ok, objects} = GitStore.objects_from(repo, commit)

      {:ok, info} = GitStore.pack_objects(repo, objects)
      Enum.each(objects, &remove_loose!(repo, &1.sha))

      loose = GitStore.write_blob(repo, "written later")
      assert GitStore.read_blob(repo, packed) == "packed content"
      assert GitStore.read_blob(repo, loose) == "written later"
      assert pack_files(repo) == [info.pack_path]
    end

    test "reads resolve across two packs plus loose objects", %{dir: dir, repo: repo} do
      work = Path.join(dir, "work")

      tree_a = build_file_tree(repo, work, %{"a.txt" => "alpha\n"})
      commit_a = GitStore.write_commit(repo, tree_a, [], %{name: "a", email: "a@b"}, "first")

      {:ok, objects_a} = GitStore.objects_from(repo, commit_a)
      {:ok, pack_a} = GitStore.pack_objects(repo, objects_a)

      # Warm the index cache with the first pack before a second pack exists.
      assert GitStore.has_object?(repo, commit_a)

      tree_b = build_file_tree(repo, work, %{"b.txt" => "beta\n"})

      commit_b =
        GitStore.write_commit(repo, tree_b, [commit_a], %{name: "a", email: "a@b"}, "second")

      {:ok, objects_b} = GitStore.objects_from(repo, commit_b)
      packed_a = MapSet.new(objects_a, & &1.sha)
      new_objects = Enum.reject(objects_b, &MapSet.member?(packed_a, &1.sha))

      {:ok, pack_b} = GitStore.pack_objects(repo, new_objects)
      assert pack_a.name != pack_b.name

      # A third object stays loose while the other two generations live in
      # separate packs.
      loose = GitStore.write_blob(repo, "gamma\n")
      Enum.each(objects_a ++ objects_b, &remove_loose!(repo, &1.sha))

      GitStore.invalidate_cache(repo)

      assert length(GitStore.packs(repo)) == 2
      assert GitStore.read_blob(repo, loose) == "gamma\n"

      for sha <- Enum.map(objects_a ++ objects_b, & &1.sha) do
        assert GitStore.has_object?(repo, sha)
      end

      # Pack A serves the first generation, pack B the second, loose the third.
      assert %{tree: ^tree_a} = GitStore.read_commit(repo, commit_a)
      assert %{tree: ^tree_b} = GitStore.read_commit(repo, commit_b)
      assert GitStore.read_tree(repo, tree_a) != nil
      assert GitStore.read_tree(repo, tree_b) != nil

      assert {:ok, "alpha\n"} = GitStore.read_path(repo, commit_b, "a.txt")
      assert {:ok, "beta\n"} = GitStore.read_path(repo, commit_b, "b.txt")

      assert {:ok, blobs} = GitStore.walk_blobs(repo, commit_b)
      assert Enum.map(blobs, & &1.path) == ["a.txt", "b.txt"]

      assert {:ok, repacked} = GitStore.objects_from(repo, commit_b)

      assert Enum.map(repacked, & &1.sha) |> Enum.sort() ==
               objects_b |> Enum.map(& &1.sha) |> Enum.sort()

      changes = GitStore.diff_trees(repo, nil, tree_b)
      assert Enum.map(changes, & &1.path) == ["a.txt", "b.txt"]
    end

    test "pack_objects/3 rejects an empty list and invalid objects", %{repo: repo} do
      assert GitStore.pack_objects(repo, []) == {:error, :no_objects}

      assert {:error, {:sha_mismatch, _}} =
               GitStore.pack_objects(repo, [
                 %{sha: String.duplicate("0", 40), type: :blob, data: "x"}
               ])

      assert pack_files(repo) == []
    end

    test "duplicate objects are packed once", %{repo: repo} do
      sha = GitStore.write_blob(repo, "duplicate content")
      object = %{sha: sha, type: :blob, data: "duplicate content"}

      assert {:ok, info} = GitStore.pack_objects(repo, [object, object])
      assert info.objects == 1
      assert length(GitStore.packs(repo)) == 1

      remove_loose!(repo, sha)
      assert GitStore.read_blob(repo, sha) == "duplicate content"
    end

    test "read_raw/2 and present_shas/2 answer without a commit", %{repo: repo} do
      first = GitStore.write_blob(repo, "first")
      second = GitStore.write_blob(repo, "second")
      {:ok, _info} = GitStore.pack_objects(repo, [%{sha: first, type: :blob, data: "first"}])
      remove_loose!(repo, first)

      missing = String.duplicate("0", 40)
      assert {:ok, {:blob, "first"}} = GitStore.read_raw(repo, first)
      assert {:error, :not_found} = GitStore.read_raw(repo, missing)

      assert GitStore.present_shas(repo, [first, second, missing, "not-a-sha"]) ==
               [first, second]
    end

    test "has_object?/2 rejects non-hex 40-byte input", %{repo: repo} do
      refute GitStore.has_object?(repo, "../" <> String.duplicate("a", 37))
    end

    test "a pack written outside pack_objects/3 is found on a read miss", %{repo: repo} do
      data = "written out of process"
      sha = GitStore.write_blob(repo, data)

      # Seed an empty cache so the new pack is invisible until the miss reloads.
      assert GitStore.packs(repo) == []

      {:ok, encoded} = Pack.encode([%{sha: sha, type: :blob, data: data}])
      idx = Index.encode(encoded.entries, encoded.checksum)
      name = "pack-" <> Base.encode16(encoded.checksum, case: :lower)
      dir = Path.join([repo.home_dir, "objects", "pack"])
      File.write!(Path.join(dir, name <> ".pack"), encoded.pack)
      File.write!(Path.join(dir, name <> ".idx"), idx)

      remove_loose!(repo, sha)

      assert GitStore.read_blob(repo, sha) == data
      assert GitStore.has_object?(repo, sha)
    end

    test "temporary pack files are not discovered", %{repo: repo} do
      pack_dir = Path.join([repo.home_dir, "objects", "pack"])
      File.write!(Path.join(pack_dir, "tmp-1-pack-abc.idx.tmp"), "junk")
      GitStore.invalidate_cache(repo)

      assert GitStore.packs(repo) == []
      assert pack_files(repo) == []
    end

    test "loose_objects/1 lists loose objects without reading content", %{repo: repo} do
      sha = GitStore.write_blob(repo, "hello\n")

      assert [%{sha: ^sha, size: size, path: path}] = GitStore.loose_objects(repo)
      assert size > 0
      assert File.exists?(path)
      refute loose_file?(repo, String.duplicate("0", 40))
    end

    test "a corrupt pack degrades to a missing object", %{repo: repo} do
      data = "corrupt me\n"
      sha = GitStore.write_blob(repo, data)
      tree = GitStore.write_tree(repo, [%{name: "a.txt", mode: "100644", type: :blob, ref: sha}])
      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "root")
      {:ok, objects} = GitStore.objects_from(repo, commit)

      {:ok, info} = GitStore.pack_objects(repo, objects)
      Enum.each(objects, &remove_loose!(repo, &1.sha))
      File.write!(info.pack_path, binary_part(File.read!(info.pack_path), 0, 15))
      GitStore.invalidate_cache(repo)

      assert GitStore.read_blob(repo, sha) == nil
      assert GitStore.read_commit(repo, commit) == nil
    end

    test "verify_packed/2 reads through the pack and re-hashes it", %{repo: repo} do
      # A loose-only object has no packed copy to verify.
      loose_only = GitStore.write_blob(repo, "loose only")
      assert GitStore.verify_packed(repo, loose_only) == {:error, :not_packed}
      assert GitStore.verify_packed(repo, String.duplicate("0", 40)) == {:error, :not_packed}

      data = "verify me\n"
      sha = GitStore.write_blob(repo, data)
      {:ok, _info} = GitStore.pack_objects(repo, [%{sha: sha, type: :blob, data: data}])
      assert GitStore.verify_packed(repo, sha) == :ok

      # Corrupt the packed entry while the loose copy stays valid: the verifier
      # must read the pack (and fail), not the loose file (which would pass).
      pack = hd(GitStore.packs(repo))
      offset = Map.fetch!(pack.offsets, sha)
      File.write!(pack.pack_path, corrupt_entry(File.read!(pack.pack_path), offset))
      GitStore.invalidate_cache(repo)

      assert GitStore.verify_packed(repo, sha) == {:error, :corrupt}
      assert GitStore.read_blob(repo, sha) == data
    end

    test "read_loose_raw/2 reads only the loose file", %{repo: repo} do
      data = "loose only\n"
      sha = GitStore.write_blob(repo, data)

      assert {:ok, {:blob, ^data}} = GitStore.read_loose_raw(repo, sha)
      assert GitStore.read_loose_raw(repo, String.duplicate("0", 40)) == {:error, :not_found}
      assert GitStore.read_loose_raw(repo, "not-a-sha") == {:error, :not_found}

      {:ok, _info} = GitStore.pack_objects(repo, [%{sha: sha, type: :blob, data: data}])
      remove_loose!(repo, sha)

      # The packed copy answers read_raw/2, but there is no loose file left.
      assert {:ok, {:blob, ^data}} = GitStore.read_raw(repo, sha)
      assert GitStore.read_loose_raw(repo, sha) == {:error, :not_found}

      # A corrupt loose file is reported instead of being masked by the pack.
      write_garbage_loose!(repo, sha)
      assert GitStore.read_loose_raw(repo, sha) == {:error, :corrupt}
      assert GitStore.read_blob(repo, sha) == data
    end

    test "read_loose_raw/2 rejects content that hashes to a different SHA", %{repo: repo} do
      sha = String.duplicate("cd", 20)
      <<dir::binary-size(2)>> <> rest = sha
      path = Path.join([repo.home_dir, "objects", dir, rest])
      File.mkdir_p!(Path.dirname(path))
      # A valid zlib object file, but for different content under this path.
      File.write!(path, :zlib.compress("blob 5\0other"))

      assert GitStore.read_loose_raw(repo, sha) == {:error, :corrupt}
    end

    test "invalidate_cache/1 forces a re-read of pack indexes", %{repo: repo} do
      first = GitStore.write_blob(repo, "first")

      tree =
        GitStore.write_tree(repo, [%{name: "a.txt", mode: "100644", type: :blob, ref: first}])

      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "root")

      {:ok, objects} = GitStore.objects_from(repo, commit)
      {:ok, _info} = GitStore.pack_objects(repo, objects)
      assert GitStore.read_blob(repo, first) == "first"

      assert :ok = GitStore.invalidate_cache(repo)
      assert GitStore.read_blob(repo, first) == "first"
    end
  end

  describe "ignore-aware reads" do
    setup %{dir: dir, repo: repo} do
      tree =
        build_file_tree(repo, Path.join(dir, "ignored"), %{
          "README.md" => "# Cadence\n",
          "src/app.ex" => "app\n",
          "deps/dep.ex" => "dep\n",
          "nested/erl_crash.dump" => "dump\n",
          "nested/mise.db-wal" => "wal\n"
        })

      commit = GitStore.write_commit(repo, tree, [], %{name: "a", email: "a@b"}, "root")
      %{commit: commit}
    end

    test "read_path treats ignored paths as not found", %{repo: repo, commit: commit} do
      ignore = ["deps", "*.dump", "*.db*"]

      assert GitStore.read_path(repo, commit, "README.md", ignore: ignore) ==
               {:ok, "# Cadence\n"}

      assert GitStore.read_path(repo, commit, "deps/dep.ex", ignore: ignore) ==
               {:error, :not_found}

      assert GitStore.read_path(repo, commit, "nested/erl_crash.dump", ignore: ignore) ==
               {:error, :not_found}

      assert GitStore.read_path(repo, commit, "nested/mise.db-wal", ignore: ignore) ==
               {:error, :not_found}
    end

    test "list_path omits ignored entries before the cap", %{repo: repo, commit: commit} do
      ignore = ["deps", "*.db*", "*.dump"]

      assert {:ok, entries, false} = GitStore.list_path(repo, commit, "", ignore: ignore)
      assert Enum.map(entries, & &1.name) == ["nested", "src", "README.md"]

      assert {:ok, nested, false} = GitStore.list_path(repo, commit, "nested", ignore: ignore)
      assert nested == []
      assert GitStore.list_path(repo, commit, "deps", ignore: ignore) == {:error, :not_found}

      assert {:ok, entries, false} =
               GitStore.list_path(repo, commit, "", max_entries: 3, ignore: ignore)

      assert length(entries) == 3
    end

    test "walk_blobs skips ignored paths before caps", %{repo: repo, commit: commit} do
      ignore = ["deps", "*.db*", "*.dump"]

      assert {:ok, blobs} = GitStore.walk_blobs(repo, commit, max_files: 2, ignore: ignore)

      assert Enum.map(blobs, & &1.path) == ["README.md", "src/app.ex"]
    end
  end

  # Zero bytes inside one entry while keeping the pack size and trailer intact,
  # so the index is still discovered and that entry's read must fail.
  defp corrupt_entry(bin, offset) do
    size = byte_size(bin)
    take = min(16, max(size - offset, 0))
    prefix = binary_part(bin, 0, offset)
    rest = binary_part(bin, offset + take, size - offset - take)
    prefix <> :binary.copy(<<0>>, take) <> rest
  end

  defp write_garbage_loose!(repo, sha) do
    <<dir::binary-size(2)>> <> rest = sha
    path = Path.join([repo.home_dir, "objects", dir, rest])
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "not zlib")
  end

  defp remove_loose!(repo, sha) do
    <<dir::binary-size(2)>> <> rest = sha
    File.rm(Path.join([repo.home_dir, "objects", dir, rest]))
  end

  defp loose_file?(repo, sha) do
    <<dir::binary-size(2)>> <> rest = sha
    File.exists?(Path.join([repo.home_dir, "objects", dir, rest]))
  end

  defp pack_files(repo) do
    repo.home_dir
    |> Path.join("objects/pack/*.pack")
    |> Path.wildcard()
    |> Enum.sort()
  end

  defp build_file_tree(repo, dir, files) do
    Enum.each(files, fn {path, content} ->
      full = Path.join(dir, path)
      File.mkdir_p!(Path.dirname(full))
      File.write!(full, content)
    end)

    GitStore.build_tree(repo, dir)
  end

  defp write_raw_object(repo, sha, compressed) do
    <<dir::binary-size(2)>> <> rest = sha
    path = Path.join([repo.home_dir, "objects", dir, rest])
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, compressed)
  end
end
