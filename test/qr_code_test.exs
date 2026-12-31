defmodule Bonfire.Common.QRCodeTest do
  use ExUnit.Case, async: true

  # bucket this into the backend CI leg: bare `ExUnit.Case` skips the tag that `Bonfire.Common.DataCase` applies
  @moduletag :backend

  alias Bonfire.Common.QRCode
  alias Bonfire.Common.QRCode.PixelFire
  alias Bonfire.Common.QRCode.Plain
  alias Bonfire.Common.QRCode.WithIcon

  @link "https://example.local/signup/invitation/x"

  defmodule Shouting do
    @moduledoc false
    @behaviour Bonfire.Common.QRCode.Style

    @impl true
    def svg(text, opts), do: ~s(<svg width="#{opts[:width]}">#{String.upcase(text)}</svg>)
  end

  test "the plain style renders a link as a black and white SVG, 264 pixels wide unless told otherwise" do
    svg = QRCode.svg(@link, style: Plain)

    assert svg =~ ~r/^<\?xml.*<svg|^<svg/s
    # eqrcode writes the width as a float
    assert svg =~ ~s(<svg width="264.0")
    assert QRCode.svg(@link, style: Plain, width: 100) =~ ~s(<svg width="100.0")
  end

  test "without a style, uses the default one, which is pixel fire unless configured" do
    assert QRCode.svg(@link) == QRCode.svg(@link, style: PixelFire)
    assert QRCode.svg(@link) != QRCode.svg(@link, style: Plain)
  end

  test "the default style can be any module that draws a code" do
    Process.put([:bonfire_common, QRCode, :default_style], Shouting)

    assert QRCode.svg("abc") == ~s(<svg width="264">ABC</svg>)
    # a style that is asked for still comes first
    assert QRCode.svg("abc", style: Plain) == QRCode.svg("abc", style: Plain, width: 264)
    refute QRCode.svg("abc", style: Plain) =~ "ABC"
  end

  @icon ~s(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><path fill="currentColor" d="M1 1h6v6z"/></svg>)

  test "the plain style stays plain, even when there is an icon" do
    assert QRCode.svg(@link, style: Plain, icon: @icon) == QRCode.svg(@link, style: Plain)
  end

  # each draws with `WithIcon`, so what holds for the code and its icon holds for both
  for style <- [WithIcon, PixelFire] do
    describe "#{inspect(style)}" do
      @style style

      test "renders an SVG as wide as asked, and the same each time" do
        svg = QRCode.svg(@link, style: @style, width: 300)

        assert svg =~ ~r/^<svg [^>]*width="300" height="300"/
        assert svg == QRCode.svg(@link, style: @style, width: 300)
      end

      test "draws an icon in the middle, and nothing without one" do
        svg = QRCode.svg(@link, style: @style, icon: @icon)
        assert svg =~ ~s(d="M1 1h6v6z")
        assert [_, colour] = Regex.run(~r/<svg [^>]*color="(#\w+)"[^>]*viewBox="0 0 8 8"/, svg)
        assert contrast(WithIcon.light(), colour) >= 3

        without = QRCode.svg(@link, style: @style)
        refute without =~ "currentColor"
        assert QRCode.svg(@link, style: @style, icon: nil) == without
      end
    end
  end

  test "the style with an icon is black and white, and the pixel fire one is not" do
    assert fills(QRCode.svg(@link, style: WithIcon)) == ["#000000", "#ffffff"]

    assert fills(QRCode.svg(@link, style: PixelFire)) ==
             Enum.sort([WithIcon.light() | PixelFire.colours()])
  end

  defp fills(svg),
    do:
      Regex.scan(~r/fill="(#\w+)"/, svg, capture: :all_but_first)
      |> List.flatten()
      |> Enum.uniq()
      |> Enum.sort()

  describe "the drawing of a code" do
    setup do
      dark? = @link |> EQRCode.encode(:m) |> WithIcon.dark_squares()

      {:ok, dark?: dark?, size: length(dark?), rows: WithIcon.pixels(dark?, &PixelFire.colour/3)}
    end

    test "keeps every square of the code as dark or light as it was", %{
      dark?: dark?,
      size: size,
      rows: rows
    } do
      code = rows |> Enum.slice(4, size) |> Enum.map(&Enum.slice(&1, 4, size))

      # the positive first: there is a code to compare, with both kinds of square
      assert dark? |> List.flatten() |> Enum.uniq() |> Enum.sort() == [false, true]

      assert Enum.map(code, fn row -> Enum.map(row, &(&1 != WithIcon.light())) end) == dark?
    end

    test "has only an empty margin of 4 squares around the code", %{size: size, rows: rows} do
      assert length(rows) == size + 8
      assert Enum.all?(rows, &(length(&1) == size + 8))

      {above, rest} = Enum.split(rows, 4)
      {code, below} = Enum.split(rest, size)
      sides = Enum.flat_map(code, &(Enum.take(&1, 4) ++ Enum.take(&1, -4)))

      assert Enum.uniq(List.flatten([above, below, sides])) == [WithIcon.light()]
    end

    test "clears the middle for an icon, and leaves the rest of the code as it was" do
      dark? = @link |> EQRCode.encode(:q) |> WithIcon.dark_squares()
      cleared = WithIcon.clear_middle(dark?)
      size = length(dark?)
      middle = div(size, 2)

      changed =
        for {{before, now}, y} <- Enum.with_index(Enum.zip(dark?, cleared)),
            {{was, is}, x} <- Enum.with_index(Enum.zip(before, now)),
            was != is,
            do: {x, y}

      # the positive first: some dark squares were there to clear
      assert changed != []
      refute cleared |> Enum.at(middle) |> Enum.at(middle)

      # only near the middle, and few enough for the error correction to make up for
      assert Enum.all?(changed, fn {x, y} ->
               abs(x - middle) <= size * 0.15 and abs(y - middle) <= size * 0.15
             end)

      assert length(changed) < 0.08 * size * size
    end
  end

  test "the colours of the fire all contrast with the light one, so it scans" do
    for colour <- PixelFire.colours(), do: assert(contrast(WithIcon.light(), colour) >= 3, colour)
  end

  # the WCAG contrast ratio of two hex colours, the lighter one first
  defp contrast(light, dark), do: (luminance(light) + 0.05) / (luminance(dark) + 0.05)

  defp luminance("#" <> hex) do
    [r, g, b] =
      for <<channel::binary-size(2) <- hex>> do
        value = String.to_integer(channel, 16) / 255
        if value <= 0.04045, do: value / 12.92, else: ((value + 0.055) / 1.055) ** 2.4
      end

    0.2126 * r + 0.7152 * g + 0.0722 * b
  end
end
