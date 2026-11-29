defmodule Bonfire.Common.Secret do
  @moduledoc """
  A secret (an API key, a signing secret) that hides itself: `inspect/1` shows `**redacted**` wherever the secret is, alone, inside a struct, or in the arguments of a crash report or a stacktrace, and it has no JSON encoding (`Jason.encode/1` raises `Protocol.UndefinedError`), nor a string form, so it cannot go into a log line or a response by accident.

  The value is kept in a closure, so that not even `inspect(secret, structs: false)` shows it. Only `reveal/1` gives it: call it where the secret is used (the call to the service it is the key for), and pass the wrapper everywhere else.

  `Bonfire.Common.Encrypted.Binary` loads the secrets it stores as this.
  """

  @enforce_keys [:reveal]
  defstruct [:reveal, :source]

  @opaque t :: %__MODULE__{}

  @typedoc "Where a secret read from Settings came from: `:user` (the user's own setting), `:instance` (stored for the instance), `:config` (a config file, or the runtime config, with no variable named), `{:default_from_env, \"VAR\"}` (the server's environment), or `nil` when it is not known. These are the layers of `Bonfire.Common.Settings`, from the most specific."
  @type source :: :user | :instance | :config | {:default_from_env, String.t()} | nil

  @doc "Wraps a value. The `source` says where it came from, when it is read from Settings (see `source/1`)."
  @spec new(String.t(), source()) :: t()
  def new(value, source \\ nil) when is_binary(value),
    do: %__MODULE__{reveal: fn -> value end, source: source}

  @doc "Where the secret came from. It says nothing of the value."
  @spec source(t() | nil) :: source()
  def source(%__MODULE__{source: source}), do: source
  def source(nil), do: nil

  @doc "The value of a secret, or `nil` for no secret (an empty column)."
  @spec reveal(t() | nil) :: String.t() | nil
  def reveal(nil), do: nil
  def reveal(%__MODULE__{reveal: reveal}), do: reveal.()

  @doc """
  Encrypts a text (or a secret) with `Bonfire.Common.Vault` for a setting stored in JSON: the encrypted bytes as base64. `{:error, :could_not_encrypt}` when the vault has no key.
  """
  @spec encrypt(String.t() | t()) :: {:ok, String.t()} | {:error, :could_not_encrypt}
  def encrypt(%__MODULE__{} = secret), do: secret |> reveal() |> encrypt()

  def encrypt(plain) when is_binary(plain) do
    case Bonfire.Common.Vault.encrypt(plain) do
      {:ok, encrypted} -> {:ok, Base.encode64(encrypted)}
      _ -> {:error, :could_not_encrypt}
    end
  rescue
    # the vault is not running, or has no key; not the error itself, which can hold the text
    _ -> {:error, :could_not_encrypt}
  end

  @doc "A secret from what `encrypt/1` made, with the `source` it was read from. `{:error, :could_not_decrypt}` for anything that is not the encrypted text of one of the vault's keys."
  @spec decrypt(term(), source()) :: {:ok, t()} | {:error, :could_not_decrypt}
  def decrypt(stored, source \\ nil)

  def decrypt(stored, source) when is_binary(stored) do
    with {:ok, encrypted} <- Base.decode64(stored),
         {:ok, plain} <- Bonfire.Common.Vault.decrypt(encrypted) do
      {:ok, new(plain, source)}
    else
      _ -> {:error, :could_not_decrypt}
    end
  rescue
    _ -> {:error, :could_not_decrypt}
  end

  def decrypt(_stored, _source), do: {:error, :could_not_decrypt}

  defimpl Inspect do
    def inspect(_secret, _opts), do: "**redacted**"
  end
end
