defmodule Bonfire.Common.QRCode.Style do
  @moduledoc "How a QR code looks. A module with this behaviour can be the default style, or be asked for by name (see `Bonfire.Common.QRCode`)."

  @doc """
  The QR code for `text` as an SVG string. It is only called when `eqrcode` is available.

  Options:
  - `width`: in pixels, always set
  - `icon`: the SVG of an icon to show in the middle, or nil. A style may leave it out.
  """
  @callback svg(text :: String.t(), opts :: [width: pos_integer(), icon: String.t() | nil]) ::
              String.t()
end
