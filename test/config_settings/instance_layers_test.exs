defmodule Bonfire.Common.InstanceLayersTest do
  @moduledoc """
  The instance's stored settings are the top layer over what the config files and the runtime config (the environment) set: they overwrite it in the app config, and removing one puts back what the layers below hold, with no restart. For an ordinary setting and for a secret.

  The runtime config's part is played by `Application.put_env/3`, which is what `config/runtime.exs` does at boot.
  """
  use Bonfire.Common.DataCase, async: false

  alias Bonfire.Common.Config
  alias Bonfire.Common.ConfigSettingsRegistry
  alias Bonfire.Common.Secret
  alias Bonfire.Common.Settings
  require Bonfire.Common.Settings
  require Bonfire.Common.Config

  @env "INSTANCE_LAYERS_TEST_VAR"
  @plain [:bonfire_common, :layer_probe]
  @nested [:bonfire_common, :layer_nested, :a]
  @secret [:bonfire_common, :layer_secret, :key]
  @tracked [:bonfire_common, :layer_tracked]
  @secret_opts [type: :secret, default_from_env: @env]

  setup do
    original = ConfigSettingsRegistry.cached_data()

    :persistent_term.put(
      ConfigSettingsRegistry,
      original
      |> Map.update(:secrets, %{}, &Map.put(&1, @secret, @secret_opts))
      |> Map.update(:tracked, %{}, &Map.put(&1, @tracked, track_overrides: true))
    )

    on_exit(fn ->
      :persistent_term.put(ConfigSettingsRegistry, original)
      System.delete_env(@env)

      for key <- [:layer_probe, :layer_nested, :layer_secret, :layer_tracked],
          do: Application.delete_env(:bonfire_common, key)

      clear_baseline()
    end)

    clear_baseline()
    System.delete_env(@env)
    :ok
  end

  # what the instance overlay recorded of the layers below (see `Bonfire.Common.Settings.Baseline`)
  defp clear_baseline do
    for {key, _} <- Application.get_all_env(:bonfire_settings_baseline),
        do: Application.delete_env(:bonfire_settings_baseline, key)
  end

  # only the probes' own entries, as `{keys, entry}`: the instance's other stored settings are recorded too
  defp baseline_entries do
    case Application.get_env(:bonfire_settings_baseline, :bonfire_common) do
      %{} = tree ->
        for {key, below} <- tree,
            key in [:layer_probe, :layer_nested, :layer_secret, :layer_tracked],
            entry <- leaves([key], below),
            do: entry

      _ ->
        []
    end
  end

  defp leaves(keys, %{} = level),
    do: Enum.flat_map(level, fn {key, below} -> leaves(keys ++ [key], below) end)

  defp leaves(keys, entry), do: [{keys, entry}]

  defp put_instance(keys, value),
    do: Settings.put(keys, value, scope: :instance, skip_boundary_check: true)

  defp delete_instance(keys),
    do: Settings.delete(keys, scope: :instance, skip_boundary_check: true)

  test "an ordinary setting set by the runtime config, overridden at instance scope and removed, is back, with no restart" do
    Application.put_env(:bonfire_common, :layer_probe, "from the runtime config")

    assert {:ok, _} = put_instance(@plain, "stored by the instance")
    assert "stored by the instance" == Config.get(@plain)
    assert "stored by the instance" == Settings.get(@plain, nil)

    assert {:ok, _} = delete_instance(@plain)
    assert "from the runtime config" == Application.get_env(:bonfire_common, :layer_probe)
    assert "from the runtime config" == Config.get(@plain)
    assert "from the runtime config" == Settings.get(@plain, nil)
  end

  test "a nested ordinary setting is back too, beside its siblings" do
    Application.put_env(:bonfire_common, :layer_nested,
      a: "from the runtime config",
      b: "sibling"
    )

    assert {:ok, _} = put_instance(@nested, "stored by the instance")
    assert "stored by the instance" == Config.get(@nested)

    assert {:ok, _} = delete_instance(@nested)
    assert "from the runtime config" == Config.get(@nested)
    assert "sibling" == Config.get([:bonfire_common, :layer_nested, :b])
  end

  test "a setting that no lower layer set is gone when removed" do
    assert {:ok, _} = put_instance(@plain, "stored by the instance")
    assert {:ok, _} = delete_instance(@plain)

    assert nil == Config.get(@plain)
    assert "code default" == Settings.get(@plain, "code default")
  end

  test "overriding twice before removing still puts back what the layers below hold, not the first override" do
    Application.put_env(:bonfire_common, :layer_probe, "from the runtime config")

    assert {:ok, _} = put_instance(@plain, "first")
    assert {:ok, _} = put_instance(@plain, "second")
    assert {:ok, _} = delete_instance(@plain)

    assert "from the runtime config" == Config.get(@plain)
  end

  test "a secret set by the runtime config, overridden at instance scope and removed, is back, in the config and in Settings.get" do
    Application.put_env(:bonfire_common, :layer_secret, key: "from_the_runtime_config")

    # before anything is stored: the layer below, which the config holds as it is
    below = Settings.get(@secret, nil, @secret_opts)
    assert "from_the_runtime_config" == Secret.reveal(below)
    assert {:default_from_env, @env} == Secret.source(below)

    assert {:ok, _} = put_instance(@secret, "sk_the_instances")
    stored = Settings.get(@secret, nil, @secret_opts)
    assert "sk_the_instances" == Secret.reveal(stored)
    assert :instance == Secret.source(stored)

    # the app config holds the ciphertext, which is what the write-through writes
    in_config = Config.get(@secret)
    assert is_binary(in_config)
    refute in_config =~ "sk_the_instances"
    refute in_config == "from_the_runtime_config"

    assert {:ok, _} = delete_instance(@secret)

    assert "from_the_runtime_config" == Config.get(@secret)
    back = Settings.get(@secret, nil, @secret_opts)
    assert "from_the_runtime_config" == Secret.reveal(back)
    assert {:default_from_env, @env} == Secret.source(back)
  end

  describe "what is recorded of the layers below" do
    alias Bonfire.Common.Settings.Baseline

    test "an ordinary setting with nothing below gets no entry, and removing it deletes it" do
      assert {:ok, _} = put_instance(@plain, "stored by the instance")
      assert :error == Baseline.get(:bonfire_common, [:layer_probe])
      assert [] == baseline_entries()

      assert {:ok, _} = delete_instance(@plain)
      assert nil == Config.get(@plain)
      assert [] == baseline_entries()
    end

    test "an ordinary setting with nothing below, written twice and removed, is gone: the first write is not taken for a lower layer" do
      assert {:ok, _} = put_instance(@plain, "first")
      assert {:ok, _} = put_instance(@plain, "second")
      assert [] == baseline_entries()

      assert {:ok, _} = delete_instance(@plain)
      assert nil == Config.get(@plain)
    end

    test "with the stored row loaded from the database, written twice with nothing below and removed, the key is deleted, not restored to the first value" do
      assert {:ok, _} = put_instance(@plain, "first")

      # the row as the next write reads it: keys come back through `SettingsJSONSerdeData.load` (existing atoms)
      row = Bonfire.Common.Repo.get(Bonfire.Data.Identity.Settings, Settings.instance_scope())
      assert %{bonfire_common: %{layer_probe: _}} = row.json

      assert {:ok, _} = put_instance(@plain, "second")
      assert [] == baseline_entries()

      # (a string value is read back as an atom: `Settings.put` converts values with `input_to_atoms`)
      assert :second == Config.get(@plain)

      assert {:ok, _} = delete_instance(@plain)
      assert nil == Config.get(@plain)
      assert [] == baseline_entries()
    end

    test "snapshot/2 knows a key the instance already stored when the stored copy has string keys, and still records one it did not" do
      Application.put_env(:bonfire_common, :layer_probe, "from the runtime config")
      tree = %{bonfire_common: %{layer_probe: "stored"}}

      # the positive first: nothing stored before, so what the config holds is a lower layer
      Baseline.snapshot(tree, %{})
      assert {:ok, "from the runtime config"} == Baseline.get(:bonfire_common, [:layer_probe])

      clear_baseline()
      Baseline.snapshot(tree, %{"bonfire_common" => %{"layer_probe" => "earlier"}})
      assert [] == baseline_entries()
    end

    test "an ordinary setting that opts in with track_overrides, with nothing below, gets a :none entry and is overridden, and removing it deletes both" do
      assert {:ok, _} = put_instance(@tracked, "stored by the instance")
      assert :none == Baseline.get(:bonfire_common, [:layer_tracked])
      assert Baseline.overridden?(:bonfire_common, [:layer_tracked])

      assert {:ok, _} = delete_instance(@tracked)
      assert [] == baseline_entries()
      refute Baseline.overridden?(:bonfire_common, [:layer_tracked])
      assert nil == Config.get(@tracked)
    end

    test "one that does not opt in is not overridden as far as the record goes, even though the instance holds it" do
      assert {:ok, _} = put_instance(@plain, "stored by the instance")
      refute Baseline.overridden?(:bonfire_common, [:layer_probe])
    end

    test "recording, reading and restoring a key does not warn about a non-atom application env key" do
      Application.put_env(:bonfire_common, :layer_nested, a: "below a", b: "below b")

      warnings =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert {:ok, _} = put_instance(@nested, "stored by the instance")
          assert Baseline.overridden?(:bonfire_common, [:layer_nested, :a])
          assert {:ok, "below a"} == Baseline.get(:bonfire_common, [:layer_nested, :a])
          assert :error == Baseline.get(:bonfire_common, [:layer_nested, :b])
          refute Baseline.overridden?(:bonfire_common, [:layer_nested, :b])

          assert {:ok, _} = delete_instance(@nested)
          refute Baseline.overridden?(:bonfire_common, [:layer_nested, :a])
        end)

      refute warnings =~ "non-atom"
      assert "below a" == Config.get(@nested)
    end

    test "restoring a prefix puts back every recorded key below it and forgets them, and leaves the others" do
      Application.put_env(:bonfire_common, :layer_nested, a: "below a", b: "below b")
      Application.put_env(:bonfire_common, :layer_probe, "below probe")

      assert {:ok, _} = put_instance(@nested, "stored a")
      assert {:ok, _} = put_instance([:bonfire_common, :layer_nested, :b], "stored b")
      assert {:ok, _} = put_instance(@plain, "stored probe")

      assert {:ok, "below b"} == Baseline.get(:bonfire_common, [:layer_nested, :b])

      Baseline.restore(:bonfire_common, [:layer_nested])

      assert "below a" == Config.get(@nested)
      assert "below b" == Config.get([:bonfire_common, :layer_nested, :b])
      refute Baseline.overridden?(:bonfire_common, [:layer_nested, :a])
      refute Baseline.overridden?(:bonfire_common, [:layer_nested, :b])
      assert {:ok, "below probe"} == Baseline.get(:bonfire_common, [:layer_probe])
    end

    test "a key and a key below it are never both recorded: the first record holds, and restoring brings back the whole lower value" do
      Application.put_env(:bonfire_common, :layer_nested, %{a: "below a"})

      Baseline.snapshot(%{bonfire_common: %{layer_nested: "leaf"}})
      assert {:ok, %{a: "below a"}} == Baseline.get(:bonfire_common, [:layer_nested])

      Baseline.snapshot(%{bonfire_common: %{layer_nested: %{a: "child"}}})
      assert :error == Baseline.get(:bonfire_common, [:layer_nested, :a])
      assert [{[:layer_nested], {:value, %{a: "below a"}}}] == baseline_entries()

      Application.put_env(:bonfire_common, :layer_nested, "instance")
      Baseline.restore(:bonfire_common, [:layer_nested, :a])
      assert [{[:layer_nested], {:value, %{a: "below a"}}}] == baseline_entries()

      Baseline.restore(:bonfire_common, [:layer_nested])
      assert %{a: "below a"} == Application.get_env(:bonfire_common, :layer_nested)
      assert [] == baseline_entries()
    end

    test "an ordinary setting over an environment value gets an entry, and removing it restores the value and forgets the entry" do
      Application.put_env(:bonfire_common, :layer_probe, "from the runtime config")

      assert {:ok, _} = put_instance(@plain, "stored by the instance")
      assert {:ok, "from the runtime config"} == Baseline.get(:bonfire_common, [:layer_probe])

      assert {:ok, _} = delete_instance(@plain)
      assert "from the runtime config" == Config.get(@plain)
      assert [] == baseline_entries()
    end

    test "a secret with nothing below gets a :none entry, reads as the instance's, and removing it deletes the entry and the value" do
      assert {:ok, _} = put_instance(@secret, "sk_the_instances")
      assert :none == Baseline.get(:bonfire_common, [:layer_secret, :key])
      assert Baseline.overridden?(:bonfire_common, [:layer_secret, :key])

      stored = Settings.get(@secret, nil, @secret_opts)
      assert "sk_the_instances" == Secret.reveal(stored)
      assert :instance == Secret.source(stored)

      assert {:ok, _} = delete_instance(@secret)
      assert [] == baseline_entries()
      refute Baseline.overridden?(:bonfire_common, [:layer_secret, :key])
      assert nil == Config.get(@secret)
    end
  end

  test "a secret stored as nil (cleared) is nothing, and not the environment's, until it is removed" do
    Application.put_env(:bonfire_common, :layer_secret, key: "from_the_runtime_config")
    System.put_env(@env, "from_the_variable")

    assert {:ok, _} = put_instance(@secret, nil)
    assert nil == Settings.get(@secret, nil, @secret_opts)

    assert {:ok, _} = delete_instance(@secret)

    assert "from_the_runtime_config" ==
             Settings.get(@secret, nil, @secret_opts) |> Secret.reveal()
  end
end
