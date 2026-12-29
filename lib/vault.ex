defmodule Bonfire.Common.Vault do
  @moduledoc """
  The vault that encrypts secrets stored in the database, such as an API key a user pastes in (see `Bonfire.Common.Encrypted.Binary`, the field type that uses it). It is started with the app.

  The key comes from the `ENCRYPTION_KEY` environment variable (or the file named by `ENCRYPTION_KEY_FILE`), and when that is not set, from `SECRET_KEY_BASE`. Either way the key is the SHA-256 of the string, so the same string gives the same key from both variables: to stop depending on `SECRET_KEY_BASE` (e.g. if rotating it), copy its current value into `ENCRYPTION_KEY`, and the stored secrets stay readable after `SECRET_KEY_BASE` changes.

  To change the key, put the new one in `ENCRYPTION_KEY` and the old one in `ENCRYPTION_OLD_KEYS` (several, separated by commas). A stored secret says which key it was written with, so the old keys only read, and new secrets are written with the new key.

  With neither `ENCRYPTION_KEY` nor `SECRET_KEY_BASE` set the vault has no key: it starts, but refuses to encrypt, so nothing secret is stored in plain text.
  """
  # TODO: use the vault for the other secrets now only read from env vars (mail, S3 uploads, and so on): an admin sets them in instance Settings, stored with `Bonfire.Common.Encrypted.Binary`, with the env vars as fallback, and a user can bring their own in their Settings. Settings are stored as plain JSON today, so this needs a way to mark a setting as secret and encrypt it.
  # TODO: `Bonfire.PanDoRa.Vault` could use this vault, keeping its own key and "AES.GCM.V1" tag as a retired cipher for the data it already stored
  use Cloak.Vault, otp_app: :bonfire_common
  import Untangle

  alias Bonfire.Common.EnvSecrets

  @impl GenServer
  def init(config) do
    case ciphers() do
      [] ->
        error(
          "Neither ENCRYPTION_KEY nor SECRET_KEY_BASE is set: the vault has no key, so secrets cannot be stored"
        )

        {:ok, config}

      ciphers ->
        {:ok, Keyword.put(config, :ciphers, ciphers)}
    end
  end

  @doc """
  The ciphers the environment gives, as Cloak takes them: the first one writes, and all of them read. Empty when there is no key.
  """
  @spec ciphers() :: keyword()
  def ciphers do
    [current_key() | old_keys()]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.with_index()
    |> Enum.map(fn {key, index} ->
      # the old ones can share a label: Cloak finds the one to read with by its tag
      {if(index == 0, do: :default, else: :old), cipher(key)}
    end)
  end

  defp current_key,
    do: "ENCRYPTION_KEY" |> secret() |> derive() || "SECRET_KEY_BASE" |> secret() |> derive()

  defp old_keys,
    do:
      "ENCRYPTION_OLD_KEYS" |> secret() |> to_string() |> String.split(",") |> Enum.map(&derive/1)

  defp secret(name), do: EnvSecrets.env_or_file(name)

  # an empty value is as good as none
  defp derive(nil), do: nil

  defp derive(string) do
    if String.trim(string) == "", do: nil, else: :crypto.hash(:sha256, String.trim(string))
  end

  # the tag, which a stored secret starts with, names the key it was written with: from a fingerprint of the key, so it is the same whichever variable the key came from
  defp cipher(key) do
    fingerprint = :crypto.hash(:sha256, key) |> binary_part(0, 4) |> Base.encode16(case: :lower)
    {Cloak.Ciphers.AES.GCM, tag: "BF1:" <> fingerprint, iv_length: 12, key: key}
  end
end
