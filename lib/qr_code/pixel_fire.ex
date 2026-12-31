defmodule Bonfire.Common.QRCode.PixelFire do
  @moduledoc """
  Draws a QR code as pixel art in the colours of Bonfire's logo: the code's dark squares form a fire, with a golden middle, red at its base and around it, and black at its sides and above it, on white.

  Scanners only need dark and light to stay apart, so every colour is dark enough to contrast with white (at least 3 to 1), and still does when printed in black and white. A brighter yellow would be taken for white.

  Only the colours are chosen here: `Bonfire.Common.QRCode.WithIcon` draws the code, and the icon in the middle.
  """
  @behaviour Bonfire.Common.QRCode.Style
  alias Bonfire.Common.QRCode.WithIcon

  # from the middle of the fire outwards, the last one being the night around it
  @fire ["#dd7b00", "#de6500", "#cc3d00", "#a01414", "#000000"]

  # the size of the flame that each colour but the last fills, compared to the whole fire: each is inside the next
  @flames [0.5, 0.67, 0.84, 1.0]

  @icon_colour "#a01414"

  @impl true
  def svg(text, opts),
    do: WithIcon.svg(text, Keyword.put(opts, :icon_colour, @icon_colour), &colour/3)

  @doc "The colours of the dark squares."
  def colours, do: @fire

  @doc "The colour of the dark square in column `x` and row `y` of a code `size` squares wide."
  # The three big corner squares, 7 squares wide, which scanners look for first, are all black
  def colour(x, y, size) when y < 7 and (x < 7 or x >= size - 7), do: List.last(@fire)
  def colour(x, y, size) when y >= size - 7 and x < 7, do: List.last(@fire)

  # The colour is that of the smallest flame a square is in
  def colour(x, y, size) do
    across = 2 * (x + 0.5) / size - 1
    height = 1 - (y + 0.5) / size

    Enum.at(@fire, Enum.find_index(@flames, &in_flame?(across, height, &1)) || length(@flames))
  end

  # smaller flames start higher up, so that there is red under the fire too
  defp in_flame?(across, height, scale) do
    height = (height - 0.25 * (1 - scale)) / scale
    height > 0 and height < 1 and abs(across - sway(height)) < scale * half_width(height)
  end

  # pear-shaped: round and widest near the base, then narrowing to a tip, with a flickering edge
  defp half_width(height),
    do: 0.6 * :math.sin(:math.pi() * :math.pow(height, 0.6)) * (1 + 0.12 * :math.sin(height * 24))

  # the tip leans to one side, as if in the wind
  defp sway(height), do: 0.12 * height * :math.sin(height * 5)
end
