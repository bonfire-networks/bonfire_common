defmodule Bonfire.Common.Localise.SyncLocalisationTest do
  @moduledoc """
  The sync gathers each extension's catalogues into the app's `priv/localisation`, where the one Gettext backend compiles them, beside the catalogues the app commits there itself.
  """
  use ExUnit.Case, async: true

  # bucket this into the backend CI leg: bare `ExUnit.Case` skips the tag that `Bonfire.Common.DataCase` applies
  @moduletag :backend
  @moduletag :tmp_dir

  @translated ~s(msgid ""\nmsgstr ""\n"Language: fr\\n"\n\nmsgid "Hello"\nmsgstr "Bonjour"\n)
  @untranslated ~s(msgid ""\nmsgstr ""\n"Language: fr\\n"\n\nmsgid "Hello"\nmsgstr ""\n)
  @source ~s(msgid ""\nmsgstr ""\n\nmsgid "Hello"\nmsgstr ""\n)

  # Gettext finds the catalogues from the directory `bonfire_common` compiles in (its own), and `bonfire_common` keeps its own catalogues in its `priv/localisation`, so the backend needs the app's dir as an absolute path
  test "the backend compiles the catalogues in the app's priv/localisation" do
    assert Path.expand("priv/localisation") == Bonfire.Common.Localise.Gettext.__gettext__(:priv)
  end

  setup %{tmp_dir: tmp_dir} do
    {:ok,
     ext_a: Path.join(tmp_dir, "ext_a/priv/localisation"),
     ext_b: Path.join(tmp_dir, "ext_b/priv/localisation"),
     target: Path.join(tmp_dir, "app/priv/localisation")}
  end

  defp put(dir, rel, contents) do
    path = Path.join(dir, rel)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, contents)
  end

  defp read(dir, rel), do: File.read(Path.join(dir, rel))

  defp manifest(target),
    do: target |> Path.join(".synced") |> File.read!() |> String.split("\n", trim: true)

  test "copies each extension's translations and source, and lists them in the manifest", %{
    ext_a: ext_a,
    target: target
  } do
    put(ext_a, "fr/LC_MESSAGES/ext_a.po", @translated)
    put(ext_a, "ext_a.pot", @source)

    Bonfire.Mixer.sync_localisation([ext_a], target)

    assert {:ok, @translated} == read(target, "fr/LC_MESSAGES/ext_a.po")
    assert {:ok, @source} == read(target, "ext_a.pot")
    assert ["ext_a.pot", "fr/LC_MESSAGES/ext_a.po"] == Enum.sort(manifest(target))
  end

  test "a file the app commits at the same path wins over an extension's", %{
    ext_a: ext_a,
    target: target
  } do
    put(ext_a, "fr/LC_MESSAGES/ext_a.po", @translated)
    committed = String.replace(@translated, "Bonjour", "Salut")
    put(target, "fr/LC_MESSAGES/ext_a.po", committed)

    Bonfire.Mixer.sync_localisation([ext_a], target)

    assert {:ok, committed} == read(target, "fr/LC_MESSAGES/ext_a.po")
    refute "fr/LC_MESSAGES/ext_a.po" in manifest(target)
  end

  test "a later extension's file wins over an earlier one's at the same path", %{
    ext_a: ext_a,
    ext_b: ext_b,
    target: target
  } do
    put(ext_a, "fr/LC_MESSAGES/shared.po", @translated)
    later = String.replace(@translated, "Bonjour", "Salut")
    put(ext_b, "fr/LC_MESSAGES/shared.po", later)

    Bonfire.Mixer.sync_localisation([ext_a, ext_b], target)

    assert {:ok, later} == read(target, "fr/LC_MESSAGES/shared.po")
  end

  test "removes what it copied last time once no extension has it, but never a committed file",
       %{ext_a: ext_a, target: target} do
    put(ext_a, "fr/LC_MESSAGES/ext_a.po", @translated)
    put(target, "fr/LC_MESSAGES/bonfire.po", @translated)
    Bonfire.Mixer.sync_localisation([ext_a], target)

    File.rm!(Path.join(ext_a, "fr/LC_MESSAGES/ext_a.po"))
    Bonfire.Mixer.sync_localisation([ext_a], target)

    assert {:error, :enoent} == read(target, "fr/LC_MESSAGES/ext_a.po")
    assert {:ok, @translated} == read(target, "fr/LC_MESSAGES/bonfire.po")
  end

  test "gives each source the app commits as `<domain>.po` a `<domain>.pot` copy, for extraction to merge into",
       %{target: target} do
    put(target, "bonfire.po", @source)

    Bonfire.Mixer.sync_localisation([], target)

    assert {:ok, @source} == read(target, "bonfire.pot")
    assert {:ok, @source} == read(target, "bonfire.po")
    assert "bonfire.pot" in manifest(target)
  end

  test "a source that is the target itself (as `bonfire_common`'s symlinked `priv/localisation` is) adds nothing",
       %{tmp_dir: tmp_dir, ext_a: ext_a, target: target} do
    put(target, "fr/LC_MESSAGES/bonfire.po", @translated)

    # an extension sorted before it, whose files are already in the target by the time the target comes up as a source
    put(ext_a, "fr/LC_MESSAGES/ext_a.po", @translated)
    link = Path.join(tmp_dir, "bonfire_common/priv/localisation")
    File.mkdir_p!(Path.dirname(link))
    File.ln_s!(target, link)

    Bonfire.Mixer.sync_localisation([ext_a, link], target)

    assert ["fr/LC_MESSAGES/ext_a.po"] == manifest(target)
    assert {:ok, @translated} == read(target, "fr/LC_MESSAGES/ext_a.po")
    assert {:ok, @translated} == read(target, "fr/LC_MESSAGES/bonfire.po")
  end

  test "the sources are the deps that ship a `priv/localisation`, in a stable order", %{
    tmp_dir: tmp_dir
  } do
    put(Path.join(tmp_dir, "ext_b/priv/localisation"), "ext_b.pot", @source)
    put(Path.join(tmp_dir, "ext_a/priv/localisation"), "ext_a.pot", @source)
    File.mkdir_p!(Path.join(tmp_dir, "no_catalogues/lib"))

    deps_paths = %{
      ext_b: Path.join(tmp_dir, "ext_b"),
      no_catalogues: Path.join(tmp_dir, "no_catalogues"),
      ext_a: Path.join(tmp_dir, "ext_a")
    }

    assert [
             Path.join(tmp_dir, "ext_a/priv/localisation"),
             Path.join(tmp_dir, "ext_b/priv/localisation")
           ] == Bonfire.Mixer.localisation_sources(deps_paths)
  end

  test "skips blocked locales and catalogues with no translated string, which ex_cldr can't compile",
       %{ext_a: ext_a, target: target} do
    put(ext_a, "fr/LC_MESSAGES/ext_a.po", @translated)
    put(ext_a, "es/LC_MESSAGES/ext_a.po", @untranslated)
    put(ext_a, "tg/LC_MESSAGES/ext_a.po", @translated)

    Bonfire.Mixer.sync_localisation([ext_a], target, blocked_locales: ["tg"])

    assert {:ok, _} = read(target, "fr/LC_MESSAGES/ext_a.po")
    assert {:error, :enoent} == read(target, "es/LC_MESSAGES/ext_a.po")
    assert {:error, :enoent} == read(target, "tg/LC_MESSAGES/ext_a.po")
  end
end
