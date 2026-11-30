defmodule Bonfire.Common.VaultTest do
  @moduledoc """
  The encrypted field type (`Bonfire.Common.Encrypted.Binary`) and its vault (`Bonfire.Common.Vault`): what is written is not readable in the column, and the key comes from `ENCRYPTION_KEY`, or from `SECRET_KEY_BASE` when that is not set.

  The vault reads the environment when it starts, so each test sets the environment and restarts it, and puts both back when it ends.
  """
  # `async: false`: the environment, and the one vault of the app
  use Bonfire.Common.DataCase, async: false

  alias Bonfire.Common.Encrypted
  alias Bonfire.Common.Vault

  @vars ~w(ENCRYPTION_KEY ENCRYPTION_OLD_KEYS SECRET_KEY_BASE)
  @table "bonfire_common_vault_test"

  setup do
    previous = Map.new(@vars, &{&1, System.get_env(&1)})

    on_exit(fn ->
      Enum.each(previous, fn
        {name, nil} -> System.delete_env(name)
        {name, value} -> System.put_env(name, value)
      end)

      restart_vault()
    end)

    Enum.each(@vars, &System.delete_env/1)

    Bonfire.Common.Config.repo().query!(
      "CREATE TEMPORARY TABLE #{@table} (id serial PRIMARY KEY, secret bytea)",
      []
    )

    :ok
  end

  # a new start of the vault reads the environment again (a manual restart does not count towards the supervisor's limit)
  defp restart_vault(env \\ []) do
    Enum.each(env, fn {name, value} -> System.put_env(name, value) end)
    :ok = Supervisor.terminate_child(Bonfire.Supervisor, Vault)
    {:ok, _} = Supervisor.restart_child(Bonfire.Supervisor, Vault)
    :ok
  end

  defp repo, do: Bonfire.Common.Config.repo()

  # what the type stores, as the column holds it
  defp write!(value) do
    {:ok, dumped} = Ecto.Type.adapter_dump(Ecto.Adapters.Postgres, Encrypted.Binary, value)

    %{rows: [[id]]} =
      repo().query!("INSERT INTO #{@table} (secret) VALUES ($1) RETURNING id", [dumped])

    id
  end

  defp raw(id),
    do: repo().query!("SELECT secret FROM #{@table} WHERE id = $1", [id]).rows |> hd() |> hd()

  # what the type loads: a secret, which only `Secret.reveal/1` opens
  defp load(id), do: Ecto.Type.adapter_load(Ecto.Adapters.Postgres, Encrypted.Binary, raw(id))

  # the loaded value, revealed
  defp read(id) do
    case load(id) do
      {:ok, secret} -> {:ok, Bonfire.Common.Secret.reveal(secret)}
      other -> other
    end
  end

  test "a value loads as a secret that hides itself, and dumping takes a secret or a binary" do
    restart_vault([{"ENCRYPTION_KEY", "a key for the tests"}])

    id = write!("sk_live_a_secret_key")
    assert {:ok, loaded} = load(id)
    assert is_struct(loaded, Bonfire.Common.Secret)
    refute inspect(loaded) =~ "sk_live_a_secret_key"
    assert "**redacted**" == inspect(loaded)

    # a secret dumps as the binary does, and reads back the same
    secret_id = write!(Bonfire.Common.Secret.new("sk_live_from_a_secret"))
    refute raw(secret_id) =~ "sk_live_from_a_secret"
    assert {:ok, "sk_live_from_a_secret"} == read(secret_id)

    # casting wraps a binary, so a struct that was just built holds a secret too
    assert {:ok, cast} = Ecto.Type.cast(Encrypted.Binary, "sk_live_cast")
    assert is_struct(cast, Bonfire.Common.Secret)
    assert "sk_live_cast" == Bonfire.Common.Secret.reveal(cast)

    # and what is neither is refused
    assert :error = Ecto.Type.adapter_dump(Ecto.Adapters.Postgres, Encrypted.Binary, 123)
    assert :error == Ecto.Type.cast(Encrypted.Binary, %{not: "a secret"})
  end

  test "a value written through the field type is not in the column, and reads back equal" do
    restart_vault([{"ENCRYPTION_KEY", "a key for the tests"}])

    id = write!("sk_live_a_secret_key")

    refute raw(id) =~ "sk_live_a_secret_key"
    assert {:ok, "sk_live_a_secret_key"} == read(id)
  end

  test "a value written with an old key reads after a new key is added" do
    restart_vault([{"ENCRYPTION_KEY", "the old key"}])
    old_id = write!("written with the old key")

    restart_vault([{"ENCRYPTION_KEY", "the new key"}, {"ENCRYPTION_OLD_KEYS", "the old key"}])

    assert {:ok, "written with the old key"} == read(old_id)

    # new values are written with the new key
    new_id = write!("written with the new key")
    restart_vault([{"ENCRYPTION_KEY", "the new key"}, {"ENCRYPTION_OLD_KEYS", ""}])
    assert {:ok, "written with the new key"} == read(new_id)
    assert {:error, _} = Vault.decrypt(raw(old_id))
  end

  test "with ENCRYPTION_KEY unset, the key comes from SECRET_KEY_BASE" do
    restart_vault([{"SECRET_KEY_BASE", "a secret key base"}])
    id = write!("written with the secret key base")
    assert {:ok, "written with the secret key base"} == read(id)

    # and it is the key of the same string given as ENCRYPTION_KEY
    System.delete_env("SECRET_KEY_BASE")
    restart_vault([{"ENCRYPTION_KEY", "a secret key base"}])
    assert {:ok, "written with the secret key base"} == read(id)
  end

  test "a value written with the key from SECRET_KEY_BASE still reads after SECRET_KEY_BASE changes, when its old value is put in ENCRYPTION_KEY" do
    restart_vault([{"SECRET_KEY_BASE", "the first secret key base"}])
    id = write!("kept across the change")

    # control: with the changed SECRET_KEY_BASE alone, it cannot be read
    restart_vault([{"SECRET_KEY_BASE", "the second secret key base"}])
    assert {:error, _} = Vault.decrypt(raw(id))

    restart_vault([
      {"SECRET_KEY_BASE", "the second secret key base"},
      {"ENCRYPTION_KEY", "the first secret key base"}
    ])

    assert {:ok, "kept across the change"} == read(id)
  end

  test "a base64 string of 32 bytes gives the same key from both variables" do
    string = Base.encode64(:crypto.strong_rand_bytes(32))

    restart_vault([{"SECRET_KEY_BASE", string}])
    id = write!("same string, same key")

    System.delete_env("SECRET_KEY_BASE")
    restart_vault([{"ENCRYPTION_KEY", string}])
    assert {:ok, "same string, same key"} == read(id)
  end

  test "with neither set, a secret is refused and nothing is stored in plain text" do
    restart_vault()

    assert :error = Ecto.Type.adapter_dump(Ecto.Adapters.Postgres, Encrypted.Binary, "plain")
    assert %{rows: [[0]]} = repo().query!("SELECT count(*) FROM #{@table}", [])
  end
end
