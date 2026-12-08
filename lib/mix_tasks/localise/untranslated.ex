defmodule Mix.Tasks.Bonfire.Localise.Untranslated do
  use Mix.Task
  alias Bonfire.Common.Localise.CatalogueCoverage

  @shortdoc "Reports strings that are wrapped in `l(...)` but not yet translated"

  @moduledoc """
  Scans the per-locale gettext catalogs and reports every message that is
  *correctly wrapped* for localisation (so it exists in a `.po` catalog) but
  has an empty translation for a given locale.

  This covers gap #1 ("wrapped but untranslated"): it does NOT find hardcoded
  strings that were never wrapped in `l(...)` (those never reach a catalog).
  Run `just localise-extract` (and `just mix gettext.merge priv/localisation`)
  first so catalogs are in sync with the source before trusting the numbers.

  The matrix is `locale × source-domain`: domains are taken from the root
  source templates (`<root>/<domain>.po`), so a domain that has **no
  per-locale catalog at all** (never merged for that locale) is reported as
  `never_merged` with every msgid counted as untranslated — instead of being
  silently invisible (the earlier blind spot that hid `bonfire_ui_groups`).

  Catalogs are parsed with `Expo` (the same PO parser Gettext uses), so
  multi-line msgids, plurals and obsolete entries are handled correctly —
  unlike a naive `grep '^msgstr ""'`.

  ## Usage

      # summary table for every locale and domain
      just mix bonfire.localise.untranslated

      # one locale only
      just mix bonfire.localise.untranslated --locale de

      # also print each missing msgid
      just mix bonfire.localise.untranslated --locale de --list

      # restrict to one extension/domain
      just mix bonfire.localise.untranslated --locale de --domain bonfire_ui_common

      # machine-readable output for a coverage dashboard
      just mix bonfire.localise.untranslated --csv priv/untranslated.csv

  ## Options

    * `--locale` - only this locale (e.g. `de`). Repeatable. Default: all locales found.
    * `--domain` - only this domain/extension (e.g. `bonfire_ui_common`). Default: all.
    * `--list` - print every untranslated msgid, not just counts.
    * `--include-fuzzy` - count fuzzy (needs-review) entries as translated. Default: fuzzy counts as untranslated.
    * `--include-obsolete` - include obsolete (`#~`) entries. Default: skipped.
    * `--csv PATH` - also write a `locale,domain,status,total,untranslated,fuzzy,percent` CSV.
    * `--path PATH` - override the localisation root (default: this extension's `priv/localisation`).
  """

  @switches [
    locale: :keep,
    domain: :string,
    list: :boolean,
    include_fuzzy: :boolean,
    include_obsolete: :boolean,
    csv: :string,
    path: :string
  ]

  @impl Mix.Task
  def run(argv) do
    {opts, _, _} = OptionParser.parse(argv, switches: @switches)

    root = localisation_root(opts[:path])

    if not File.dir?(root) do
      Mix.raise("Localisation directory not found: #{root}")
    end

    only_locales = Keyword.get_values(opts, :locale)
    only_domain = opts[:domain]
    include_fuzzy? = opts[:include_fuzzy] == true
    include_obsolete? = opts[:include_obsolete] == true

    rows =
      CatalogueCoverage.rows(root,
        only_locales: only_locales,
        only_domain: only_domain,
        include_fuzzy?: include_fuzzy?,
        include_obsolete?: include_obsolete?
      )
      |> Enum.map(fn row ->
        if opts[:list] == true and row.missing != [] do
          tag = if row.status == :never_merged, do: " (NEVER MERGED)", else: ""

          Mix.shell().info(
            "\n# #{row.locale}/#{row.domain}#{tag} — #{length(row.missing)} untranslated"
          )

          Enum.each(row.missing, fn id ->
            # keep one msgid per physical line: escape embedded newlines
            Mix.shell().info("  " <> inspect(String.replace(id, "\n", "\\n")))
          end)
        end

        Map.drop(row, [:missing])
      end)

    print_summary(rows)
    if csv = opts[:csv], do: write_csv(csv, rows)

    :ok
  end

  # Resolve the directory that holds `<locale>/LC_MESSAGES/<domain>.po`.
  # Prefer the editable source catalogs inside this extension over the
  # compiled build copy, so the report reflects what translators commit.
  defp localisation_root(nil) do
    [
      Path.expand("../../../priv/localisation", __DIR__),
      Path.expand("priv/localisation", File.cwd!())
    ]
    |> Enum.find(&File.dir?/1)
    |> Kernel.||(Path.expand("../../../priv/localisation", __DIR__))
  end

  defp localisation_root(path), do: Path.expand(path)

  defp print_summary(rows) do
    by_locale =
      rows
      |> Enum.group_by(& &1.locale)
      |> Enum.map(fn {locale, locale_rows} ->
        total = Enum.sum(Enum.map(locale_rows, & &1.total))
        untranslated = Enum.sum(Enum.map(locale_rows, & &1.untranslated))
        {locale, total, untranslated, percent(total, untranslated)}
      end)
      |> Enum.sort_by(fn {_, _, _, pct} -> pct end)

    Mix.shell().info("\n=== Untranslated by locale (worst first) ===")
    Mix.shell().info(String.pad_trailing("locale", 12) <> "translated / total   coverage")

    Enum.each(by_locale, fn {locale, total, untranslated, pct} ->
      Mix.shell().info(
        String.pad_trailing(locale, 12) <>
          String.pad_trailing("#{total - untranslated} / #{total}", 21) <>
          "#{pct}%"
      )
    end)

    grand_total = Enum.sum(Enum.map(rows, & &1.total))
    grand_missing = Enum.sum(Enum.map(rows, & &1.untranslated))

    Mix.shell().info(
      "\nTotal: #{grand_missing} untranslated out of #{grand_total} message slots " <>
        "across #{length(Enum.uniq(Enum.map(rows, & &1.locale)))} locales."
    )

    print_never_merged(rows)
  end

  # Surface the blind spot explicitly: domains that have NO per-locale catalog
  # (so `mix gettext.merge` was never run for them) — every msgid there falls
  # back to the source English at runtime, regardless of translation effort.
  defp print_never_merged(rows) do
    never = Enum.filter(rows, &(&1.status == :never_merged))

    if never != [] do
      by_domain =
        never
        |> Enum.group_by(& &1.domain)
        |> Enum.map(fn {domain, drows} ->
          {domain, hd(drows).total, drows |> Enum.map(& &1.locale) |> Enum.sort()}
        end)
        |> Enum.sort_by(fn {_, msgids, _} -> -msgids end)

      Mix.shell().info(
        "\n=== NEVER MERGED — domains with no per-locale catalog (run `just mix gettext.merge priv/localisation`) ==="
      )

      Enum.each(by_domain, fn {domain, msgids, locales} ->
        Mix.shell().info(
          String.pad_trailing(domain, 32) <>
            String.pad_trailing("#{msgids} msgids", 14) <>
            "missing in: #{Enum.join(locales, ", ")}"
        )
      end)

      Mix.shell().info(
        "\n#{length(by_domain)} domain(s) never merged — these are invisible to a plain catalog scan."
      )
    end
  end

  defp write_csv(path, rows) do
    header = "locale,domain,status,total,untranslated,fuzzy,percent\n"

    body =
      rows
      |> Enum.sort_by(&{&1.locale, &1.domain})
      |> Enum.map_join("\n", fn r ->
        "#{r.locale},#{r.domain},#{r.status},#{r.total},#{r.untranslated},#{r.fuzzy}," <>
          "#{percent(r.total, r.untranslated)}"
      end)

    File.mkdir_p!(Path.dirname(path))
    File.write!(path, header <> body <> "\n")
    Mix.shell().info("\nWrote CSV: #{Path.relative_to_cwd(path)}")
  end

  defp percent(0, _), do: 100.0
  defp percent(total, untranslated), do: Float.round((total - untranslated) / total * 100, 1)
end
