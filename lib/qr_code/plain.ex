defmodule Bonfire.Common.QRCode.Plain do
  @moduledoc "Draws a QR code in plain black and white, without an icon."
  @behaviour Bonfire.Common.QRCode.Style

  @impl true
  def svg(text, opts) do
    text
    |> EQRCode.encode()
    |> EQRCode.svg(width: opts[:width])
  end
end
