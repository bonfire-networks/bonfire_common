defmodule Bonfire.Common.QRCode do
  @moduledoc """
  Renders text (usually a link) as a QR code, for a phone to scan: the two-factor setup secret, and anything else handed out in person.

  How a code looks is up to a style, a module with the `Bonfire.Common.QRCode.Style` behaviour. Unless a caller asks for one, codes use the default style, `Bonfire.Common.QRCode.PixelFire`, which an instance or flavour can replace with `Bonfire.Common.QRCode.WithIcon` (black and white, with an icon in the middle), `Bonfire.Common.QRCode.Plain` (black and white only) or any other module:

      config :bonfire_common, Bonfire.Common.QRCode, default_style: Bonfire.Common.QRCode.WithIcon
  """

  use Bonfire.Common.Config
  alias Bonfire.Common.QRCode.PixelFire

  @doc """
  The QR code for `text` as an SVG string, or nil when `eqrcode` (an optional dependency) isn't available.

  Options:
  - `width`: in pixels, 264 unless set
  - `style`: the module that draws it, instead of the default one
  - `icon`: the SVG of an icon to show in the middle, drawn into the code so that saved and printed copies have it too (trusted markup, as it is put in as it is). `Bonfire.Common.QRCode.Plain` shows none.

      iex> Bonfire.Common.QRCode.svg("https://example.local") =~ "<svg"
      true
  """
  def svg(text, opts \\ []) when is_binary(text) do
    if available?(),
      do:
        (opts[:style] || default_style()).svg(text,
          width: opts[:width] || 264,
          icon: opts[:icon]
        )
  end

  @doc "The module that draws codes when no style is asked for."
  def default_style, do: Config.get([__MODULE__, :default_style], PixelFire)

  @doc "Whether `eqrcode` is there to make codes with."
  def available?, do: Code.ensure_loaded?(EQRCode)
end
