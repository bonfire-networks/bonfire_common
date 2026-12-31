defmodule Bonfire.Common.QRCode.WithIcon do
  @moduledoc """
  Draws a QR code in black and white with an icon in the middle, as part of the image, so that saved and printed copies have it too. Without an icon, it is an ordinary black and white code.

  The icon goes in a round space. The squares it takes away are made up for by a higher level of error correction, which makes the code a little denser. Around the code is only the empty margin of 4 squares that the QR standard asks for.

  Another style can draw its codes with `svg/3`, to only choose the colours (as `Bonfire.Common.QRCode.PixelFire` does).
  """
  @behaviour Bonfire.Common.QRCode.Style

  @light "#ffffff"
  @dark "#000000"

  # eqrcode already puts 2 light squares around the code, which are taken off so that the whole margin is drawn here
  @eqrcode_margin 2
  @margin 4

  # the round space for the icon, and the icon in it, compared to the width of the code. A bigger space stops hard black and white prints from scanning.
  @middle 0.27
  @icon 0.2

  @impl true
  def svg(text, opts), do: svg(text, opts, fn _x, _y, _size -> @dark end)

  @doc """
  As `svg/2`, with the colour of each dark square given by `colour`, a function of its column, its row and the width of the code in squares. Every colour must be dark enough to contrast with white.

  The icon is in `opts[:icon_colour]`, or else black.
  """
  def svg(text, opts, colour) when is_function(colour, 3) do
    case opts[:icon] do
      "<svg" <> icon ->
        dark_squares = text |> EQRCode.encode(error_correction(text)) |> dark_squares()

        dark_squares
        |> clear_middle()
        |> pixels(colour)
        |> draw(
          opts[:width],
          draw_icon(icon, length(dark_squares), opts[:icon_colour] || @dark)
        )

      _none ->
        text |> EQRCode.encode(:m) |> dark_squares() |> pixels(colour) |> draw(opts[:width], "")
    end
  end

  # a small code has few squares to spare: with `:q`, a 23 character link stopped scanning once turned into hard black and white
  defp error_correction(text) when byte_size(text) <= 32, do: :h
  defp error_correction(_text), do: :q

  @doc "The colour of the light squares."
  def light, do: @light

  @doc "The code's squares as rows of booleans, true for a dark one, without any margin."
  def dark_squares(%{matrix: matrix}) do
    matrix
    |> Tuple.to_list()
    |> trim()
    |> Enum.map(fn row -> row |> Tuple.to_list() |> trim() |> Enum.map(&(&1 == 1)) end)
  end

  defp trim(list), do: Enum.slice(list, @eqrcode_margin..-(@eqrcode_margin + 1)//1)

  @doc "The code's `dark_squares/1` with a round space in the middle, for an icon."
  def clear_middle(dark_squares) do
    size = length(dark_squares)
    middle = (size - 1) / 2

    for {row, y} <- Enum.with_index(dark_squares) do
      for {dark?, x} <- Enum.with_index(row),
          do: dark? and :math.sqrt((x - middle) ** 2 + (y - middle) ** 2) > size * @middle / 2
    end
  end

  @doc "The whole picture, margin included, as rows of colours, given the code's `dark_squares/1` and the function for their colour (see `svg/3`)."
  def pixels(dark_squares, colour) do
    size = length(dark_squares)
    side = List.duplicate(@light, @margin)
    empty_rows = List.duplicate(List.duplicate(@light, size + 2 * @margin), @margin)

    code =
      for {row, y} <- Enum.with_index(dark_squares) do
        squares =
          for {dark?, x} <- Enum.with_index(row),
              do: if(dark?, do: colour.(x, y, size), else: @light)

        side ++ squares ++ side
      end

    empty_rows ++ code ++ empty_rows
  end

  defp draw(rows, width, icon) do
    size = length(rows)
    colours = rows |> List.flatten() |> Enum.uniq() |> List.delete(@light)
    paths = for colour <- colours, do: ~s(<path fill="#{colour}" d="#{path(rows, colour)}"/>)

    ~s(<svg xmlns="http://www.w3.org/2000/svg" width="#{width}" height="#{width}" viewBox="0 0 #{size} #{size}" shape-rendering="crispEdges"><path fill="#{@light}" d="M0 0h#{size}v#{size}H0z"/>#{paths}#{icon}</svg>)
  end

  # `icon` is the SVG without its opening `<svg`, to add where it goes and its colour
  defp draw_icon(icon, code_size, colour) do
    side = Float.round(code_size * @icon, 2)
    start = Float.round(@margin + (code_size - side) / 2, 2)

    ~s(<svg x="#{start}" y="#{start}" width="#{side}" height="#{side}" color="#{colour}" shape-rendering="auto"#{icon})
  end

  # one rectangle per run of a colour in a row, which keeps the image much smaller than one per square
  defp path(rows, colour) do
    for {row, y} <- Enum.with_index(rows),
        {x, length} <- runs(row, colour),
        into: "",
        do: "M#{x} #{y}h#{length}v1h-#{length}z"
  end

  defp runs(row, colour) do
    row
    |> Enum.with_index()
    |> Enum.chunk_by(fn {c, _x} -> c end)
    |> Enum.flat_map(fn
      [{^colour, x} | _] = run -> [{x, length(run)}]
      _ -> []
    end)
  end
end
