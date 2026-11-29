defmodule Bonfire.Common.Encrypted.Binary do
  @moduledoc """
  An Ecto field type for a secret: it is encrypted with `Bonfire.Common.Vault` when it is written, and decrypted when it is read, so the column holds only the encrypted bytes. Use it as `field :secret_key, Bonfire.Common.Encrypted.Binary`, on a `:binary` (`bytea`) column.

  What the field holds is a `Bonfire.Common.Secret`, which hides itself from `inspect` and from JSON: open it with `Bonfire.Common.Secret.reveal/1` where the secret is used. Writing takes a `Secret` or a binary (which is wrapped when it is cast, so a struct that was just made holds a `Secret` too).

  Writing fails while the vault has no key.
  """
  # `Cloak.Ecto.Type` and not `Cloak.Ecto.Binary`: that one defines `cast/1` for strings after the overridable ones, so it cannot be overridden
  use Cloak.Ecto.Type, vault: Bonfire.Common.Vault

  alias Bonfire.Common.Secret

  @impl Ecto.Type
  def cast(nil), do: {:ok, nil}
  def cast(%Secret{} = secret), do: {:ok, secret}
  def cast(value) when is_binary(value), do: {:ok, Secret.new(value)}
  def cast(_other), do: :error

  @impl Ecto.Type
  def equal?(a, b), do: reveal(a) == reveal(b)

  defp reveal(%Secret{} = secret), do: Secret.reveal(secret)
  defp reveal(other), do: other

  # the secret is opened only to be encrypted
  def before_encrypt(%Secret{} = secret), do: Secret.reveal(secret)

  def after_decrypt(value), do: Secret.new(value)
end
