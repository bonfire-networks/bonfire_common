defmodule Bonfire.Common.HTTP.Connection do
  @moduledoc """
  Specifies connection options for HTTP requests
  """
  use Bonfire.Common.Config
  import Bonfire.Common.Opts

  def new(opts \\ []) do
    adapter = Application.get_env(:tesla, :adapter) || {Tesla.Adapter.Finch, name: Bonfire.Finch}

    Tesla.client(
      # refuses requests to private/reserved addresses, as URLs may come from users or remote servers
      # then, next to the adapter, repeats a request whose TLS 1.3 handshake a server like h2o makes `:ssl` refuse (when the activity_pub library is there)
      Enum.reject(
        [
          Tesla.Middleware.Telemetry,
          # opt-in, and before SSRF and the rest so each hop runs them again
          case opts[:follow_redirects] do
            max when is_integer(max) -> {Tesla.Middleware.FollowRedirects, max_redirects: max}
            _ -> nil
          end,
          Bonfire.Common.HTTP.SSRF,
          Bonfire.Common.Extend.maybe_module(ActivityPub.Federator.HTTP.TLSFallback)
        ],
        &is_nil/1
      ),
      adapter_options(adapter, Keyword.get(opts, :adapter, []))
    )
  end

  def adapter_options(adapter \\ Tesla.Adapter.Hackney, opts)

  def adapter_options(Tesla.Adapter.Hackney, opts) do
    opts = to_options(opts)

    adapter_options = Config.get([:http, :adapter_options]) || []
    proxy_url = Config.get([:http, :proxy_url])

    base_options = [
      connect_timeout: 10_000,
      recv_timeout: 20_000,
      # redirects followed inside the adapter would skip the SSRF check on each hop (`Bonfire.Common.HTTP.SSRF`), and the default Finch adapter doesn't follow them either
      follow_redirect: false,
      pool: :bonfire_common,
      ssl_options:
        default_http_ssl_options(opts[:ssl_options] || [], adapter_options[:ssl_options] || [])
    ]

    final_options =
      base_options
      |> Keyword.merge(to_options(adapter_options))
      |> Keyword.merge(opts)
      |> Keyword.merge(if proxy_url, do: [proxy: to_options(proxy_url)], else: [])

    {Tesla.Adapter.Hackney, final_options}
  end

  # Finch is used through an adapter that can stop reading at the `:max_body_bytes` option, which is otherwise the same adapter
  def adapter_options({Tesla.Adapter.Finch, base_opts}, opts),
    do: {Bonfire.Common.HTTP.CappedFinch, Keyword.merge(base_opts, opts)}

  def adapter_options({adapter, base_opts}, opts), do: {adapter, Keyword.merge(base_opts, opts)}
  # a bare adapter module that takes no options (e.g. `Tesla.Mock` in tests) must be passed
  # through as-is: returning `opts` here would drop the adapter, leaving Tesla with no adapter
  # to run (so `config :tesla, adapter: Tesla.Mock` would silently never take effect)
  def adapter_options(adapter, _opts) when is_atom(adapter) and not is_nil(adapter), do: adapter
  def adapter_options(_, opts), do: opts

  @doc """
  Returns default SSL options for low-level networking functions.

  You can override any option by passing a keyword list.

  ## Examples

      iex> Bonfire.Common.HTTP.Connection.default_ssl_options()
      [
        verify: :verify_peer,
        cacertfile: :certifi.cacertfile()
      ]

      iex> Bonfire.Common.HTTP.Connection.default_ssl_options(verify: :verify_none)
      [
        verify: :verify_none,
        cacertfile: :certifi.cacertfile()
      ]
  """
  def default_ssl_options(overrides \\ [], ssl_config \\ nil) do
    ssl_config = ssl_config || Config.get([:http, :adapter_options, :ssl_options]) || []

    [
      verify: :verify_peer,
      cacertfile: :certifi.cacertfile()
      # insecure: false,
      # versions: [:tlsv1, :"tlsv1.1", :"tlsv1.2"],
    ]
    |> Keyword.merge(ssl_config)
    |> Keyword.merge(overrides)
  end

  @doc """
  Returns default SSL options for low-level networking functions.

  You can override any option by passing a keyword list.

  ## Examples

      iex> Bonfire.Common.HTTP.Connection.default_ssl_options()
      [
        verify: :verify_peer,
        cacertfile: :certifi.cacertfile(),
        verify_fun: &:ssl_verify_hostname.verify_fun/3
      ]

      iex> Bonfire.Common.HTTP.Connection.default_ssl_options(verify: :verify_none)
      [
        verify: :verify_none,
        cacertfile: :certifi.cacertfile(),
        verify_fun: &:ssl_verify_hostname.verify_fun/3
      ]
  """
  def default_http_ssl_options(overrides \\ [], ssl_config \\ nil) do
    default_ssl_options(overrides, ssl_config)
    |> Keyword.put_new(:verify_fun, &:ssl_verify_hostname.verify_fun/3)
  end
end
