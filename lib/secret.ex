defmodule Bonfire.Common.Secret do
  @moduledoc """
  A secret (an API key, a signing secret) that hides itself: `inspect/1` shows `**redacted**` wherever the secret is, alone, inside a struct, or in the arguments of a crash report or a stacktrace, and it has no JSON encoding (`Jason.encode/1` raises `Protocol.UndefinedError`), nor a string form, so it cannot go into a log line or a response by accident.

  The value is kept in a closure, so that not even `inspect(secret, structs: false)` shows it. Only `reveal/1` gives it: call it where the secret is used (the call to the service it is the key for), and pass the wrapper everywhere else.

  `Bonfire.Common.Encrypted.Binary` loads the secrets it stores as this.
  """

  require Untangle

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

  @doc """
  Whether a stored text is in the vault's format (base64 of a ciphertext tagged by one of `Bonfire.Common.Vault`'s keys, `BF1:…`), whichever key wrote it. Tells a secret saved in plain text before its key was read as a secret (used until saved again) from one the vault can no longer decrypt (skipped).

      iex> encrypted?(Base.encode64(<<1, 12, "BF1:0123abcd", "ciphertext">>))
      true

      iex> encrypted?("my-api-key:fx")
      false

      iex> encrypted?(Base.encode64("some other bytes"))
      false
  """
  def encrypted?(stored) when is_binary(stored) do
    match?({:ok, <<_type, _length, "BF1:", _::binary>>}, Base.decode64(stored))
  end

  def encrypted?(_), do: false

  @doc """
  A secret setting's value at the instance's layers, for `Bonfire.Common.Settings.get/3` (after the user's own layer) and `Bonfire.Common.Config.get/3`, which read it with `type: :secret`: the most specific value set, as a `Secret` that says where it came from, or the `default` when none is. The layers, most specific first: the instance's stored value (`:instance`), then the layers the app config holds below it, which are read from the config key itself (the config files, then the environment as `config/runtime.exs` fills it: `{:default_from_env, var}` when the read names the variable, else `:config`), then `default_from_env:` itself (the variable, whose `_FILE` variant is read too), as secrets are not put in the app config from the environment at boot. A stored value is the vault's ciphertext (see `Bonfire.Common.Settings.encrypt_secrets/1`); one that cannot be decrypted (the vault's key changed) is logged and skipped, so the layer below applies, while one stored in plain text (`encrypted?/1`) is used until saved again.
  """
  def get_instance(keys, default, otp_app, opts) do
    case instance_secret(keys, otp_app, opts) do
      {:ok, secret} -> secret
      # the instance cleared it: the layers below are not asked
      :cleared -> default
      :none -> secret_default(opts) || default
    end
  end

  # The app config holds one value for the key, the top layer's: the instance's ciphertext when the key is overridden (`Baseline.overridden?/2`), else a plain value of the config files or the environment.
  defp instance_secret(keys, otp_app, opts) do
    stored = Bonfire.Common.Config.__get__(keys, nil, otp_app)

    if Bonfire.Common.Settings.Baseline.overridden?(otp_app, keys) do
      case stored do
        text when is_binary(text) and text != "" ->
          case decrypt(text, :instance) do
            {:ok, secret} ->
              {:ok, secret}

            {:error, _} ->
              if encrypted?(text) do
                Untangle.error(
                  keys,
                  "a stored secret setting could not be decrypted, so the layer below is used"
                )

                below_secret(Bonfire.Common.Settings.Baseline.get(otp_app, keys), opts)
              else
                Untangle.warn(keys, "a secret setting is stored in plain text until saved again")
                {:ok, new(text, :instance)}
              end
          end

        _ ->
          :cleared
      end
    else
      below_secret({:ok, stored}, opts)
    end
  end

  defp below_secret({:ok, value}, opts) when is_binary(value) do
    if String.trim(value) != "",
      do:
        {:ok,
         new(
           value,
           if(var = opts[:default_from_env], do: {:default_from_env, var}, else: :config)
         )},
      else: :none
  end

  defp below_secret(_nothing, _opts), do: :none

  defp secret_default(opts) do
    with var when is_binary(var) <- opts[:default_from_env],
         value when is_binary(value) <- Bonfire.Common.EnvSecrets.env_or_file(var),
         true <- String.trim(value) != "" do
      new(value, {:default_from_env, var})
    else
      _ -> nil
    end
  end

  defimpl Inspect do
    def inspect(_secret, _opts), do: "**redacted**"
  end
end
