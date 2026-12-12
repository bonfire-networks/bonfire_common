defmodule Bonfire.Common.Settings.ValueTypeTest do
  @moduledoc "`Bonfire.Common.Settings.ValueType.cast/3`: what each declared type accepts from a form or from code, what it stores, and what it refuses."
  use ExUnit.Case, async: true
  @moduletag :backend

  alias Bonfire.Common.Settings.ValueType

  test "nil and a blank always pass, as removal and unset" do
    assert {:ok, nil} = ValueType.cast({:enum, ["a"]}, nil)
    assert {:ok, ""} = ValueType.cast(:integer, "")
  end

  test "boolean takes a form's texts" do
    assert {:ok, true} = ValueType.cast(:boolean, "on")
    assert {:ok, false} = ValueType.cast(:boolean, "false")
    assert {:error, _} = ValueType.cast(:boolean, "maybe")
  end

  test "integer takes a whole number or its text, within min and max" do
    assert {:ok, 7} = ValueType.cast(:integer, " 7 ")
    assert {:error, _} = ValueType.cast(:integer, "1.5")
    assert {:error, _} = ValueType.cast(:integer, 9, max: 6)
    assert {:error, _} = ValueType.cast(:integer, 0, min: 1)
  end

  test "float takes a number or its text, within min and max" do
    assert {:ok, 1.5} = ValueType.cast(:float, "1.5")
    assert {:ok, 1.5} = ValueType.cast(:float, 1.5)
    assert {:ok, 2.0} = ValueType.cast(:float, 2)
    assert {:ok, 2.0} = ValueType.cast(:float, " 2 ")
    assert {:error, _} = ValueType.cast(:float, "abc")
    assert {:error, _} = ValueType.cast(:float, "1.5x")
    assert {:error, _} = ValueType.cast(:float, :two)
    assert {:error, _} = ValueType.cast(:float, 0.5, min: 1)
    assert {:error, _} = ValueType.cast(:float, "9.5", max: 6)
    assert {:ok, 1.0} = ValueType.cast(:float, 1, min: 1)
    assert ValueType.known?(:float)
  end

  test "a string stays the text it is, and an atom or number becomes its text" do
    assert {:ok, "007"} = ValueType.cast(:string, "007")
    assert {:ok, "bonfire"} = ValueType.cast(:string, :bonfire)
    assert {:ok, "7"} = ValueType.cast(:text, 7)
    assert {:error, _} = ValueType.cast(:string, "too long", max: 3)
  end

  test "an enum value is stored as declared, whichever form it arrives in" do
    assert {:ok, "masthead"} = ValueType.cast({:enum, ~w(minimal masthead)}, :masthead)
    assert {:ok, "masthead"} = ValueType.cast({:enum, ~w(minimal masthead)}, "masthead")
    assert {:ok, :round} = ValueType.cast({:enum, [:sharp, :round]}, "round")
    assert {:error, message} = ValueType.cast({:enum, ~w(minimal masthead)}, "x")
    assert message =~ "minimal, masthead"
  end

  test "a boolean enum value is stored as declared when a form sends it as text" do
    assert {:ok, true} = ValueType.cast({:enum, [true, false]}, "true")
    assert {:ok, false} = ValueType.cast({:enum, [true, false]}, "false")
    assert {:ok, false} = ValueType.cast({:enum, [true, false]}, false)
    assert {:error, message} = ValueType.cast({:enum, [true, false]}, "maybe")
    assert message =~ "true, false"
  end

  test "atom takes an existing atom or its text" do
    assert {:ok, :masthead} = ValueType.cast(:atom, "masthead")
    assert {:error, _} = ValueType.cast(:atom, "no_atom_by_this_name_exists_here")
  end

  test "a list takes a form's indexed map, casts each item, and is bounded by max" do
    assert {:ok, [true, false]} = ValueType.cast({:list, :boolean}, %{"1" => "off", "0" => "on"})
    assert {:error, _} = ValueType.cast({:list, :boolean}, [true, "maybe"])
    assert {:error, _} = ValueType.cast({:list, :integer}, [1, 2, 3], max: 2)
    assert ValueType.replaces?({:list, :link})
    refute ValueType.replaces?(:map)
  end

  test "a link needs a label and a safe address" do
    assert {:ok, %{name: "About", url: "/about"}} =
             ValueType.cast(:link, %{"name" => " About ", "url" => "/about"})

    assert {:error, _} = ValueType.cast(:link, %{name: "", url: "https://example.com"})
    assert {:error, _} = ValueType.cast(:link, %{name: "Bad", url: "javascript:alert(1)"})
  end

  test "markdown is checked as text" do
    assert {:ok, "**Welcome**"} = ValueType.cast(:markdown, "**Welcome**")
    assert {:error, _} = ValueType.cast(:markdown, "too long", max: 3)
    assert ValueType.known?(:markdown)
  end

  test "an image is a safe address" do
    assert {:ok, "/data/uploads/banner.png"} =
             ValueType.cast(:image, " /data/uploads/banner.png ")

    assert {:ok, "https://example.com/icon.png"} =
             ValueType.cast(:image, "https://example.com/icon.png")

    assert {:error, _} = ValueType.cast(:image, "javascript:alert(1)")
    assert {:error, _} = ValueType.cast(:image, %{url: "/x.png"})
  end

  test "an enum from config takes one of the values the config lists when written" do
    Process.put([:bonfire, :value_type_test_fonts], ["Inter", "Luciole"])

    assert {:ok, "Luciole"} = ValueType.cast({:enum_from, [:value_type_test_fonts]}, "Luciole")
    assert {:error, _} = ValueType.cast({:enum_from, [:value_type_test_fonts]}, "Comic Sans")
    assert {:error, _} = ValueType.cast({:enum_from, [:value_type_test_no_options]}, "Inter")
    assert ValueType.known?({:enum_from, [:ui, :font_families]})
  end

  test "an unknown type lets the value through, and known?/1 says it's unknown" do
    assert {:ok, "anything"} = ValueType.cast(:wat, "anything")
    refute ValueType.known?(:wat)
    assert ValueType.known?({:list, :link})
  end
end
