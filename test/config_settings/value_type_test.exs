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

  # every write path normalises, so `Bonfire.Me.Accounts.email_on_allowed_domain?/1` matches however a domain was typed
  test "a domain is stored normalised, in a list too" do
    assert {:ok, "example.com"} = ValueType.cast(:domain, "  @Example.COM ")

    assert {:ok, ["myorg.com", "b.org"]} =
             ValueType.cast({:list, :domain}, ["MyOrg.com", "@b.org"])

    # "@" alone would store "", locking signups
    assert {:ok, ["myorg.com"]} =
             ValueType.cast({:list, :domain}, ["myorg.com", "@", "MyOrg.com"])

    assert {:error, _} = ValueType.cast(:domain, 42)
    assert ValueType.known?({:list, :domain})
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

  test "a url is a safe address alone" do
    assert {:ok, "https://example.com/form"} = ValueType.cast(:url, " https://example.com/form ")
    assert {:ok, "/about"} = ValueType.cast(:url, "/about")
    assert {:error, _} = ValueType.cast(:url, "javascript:alert(1)")
    # a link is a label and an address, a url only the address
    assert {:error, _} = ValueType.cast(:url, %{name: "Form", url: "/about"})
    assert ValueType.known?(:url)
  end

  # its options are worked out for a viewer, and a write has none, so only the shape is checked
  test "an enum from a function takes a text, whatever the options" do
    type = {:enum_from_fun, {__MODULE__, :no_options}}

    assert {:ok, "01ABC"} = ValueType.cast(type, " 01ABC ")
    assert {:error, _} = ValueType.cast(type, %{id: "01ABC"})
    assert ValueType.known?(type)
    refute ValueType.known?({:enum_from_fun, "not a function"})
  end

  test "an enum from a function declared `stored_as: :atom` stores the existing atom, and refuses a text that is none" do
    type = {:enum_from_fun, {__MODULE__, :no_options}}

    assert {:ok, :relative} = ValueType.cast(type, " relative ", stored_as: :atom)
    assert {:ok, :relative} = ValueType.cast(type, :relative, stored_as: :atom)

    assert {:error, _} =
             ValueType.cast(type, "no_such_format_#{System.unique_integer([:positive])}",
               stored_as: :atom
             )

    # without it, the language "en" (an existing atom too) stays a text
    assert {:ok, "en"} = ValueType.cast(type, "en")
  end

  test "an unknown type lets the value through, and known?/1 says it's unknown" do
    assert {:ok, "anything"} = ValueType.cast(:wat, "anything")
    refute ValueType.known?(:wat)
    assert ValueType.known?({:list, :link})
  end
end
